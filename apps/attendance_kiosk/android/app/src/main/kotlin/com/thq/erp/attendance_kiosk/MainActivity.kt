package com.thq.erp.attendance_kiosk

import android.app.ActivityManager
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.os.Build
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val lockChannelName = "com.thq.erp/kiosk_lock"
    private val nfcChannelName = "com.thq.erp/kiosk_nfc"

    private var nfcChannel: MethodChannel? = null
    private var nfcReaderActive = false

    private fun isDeviceOwner(): Boolean {
        return try {
            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
            dpm.isDeviceOwnerApp(packageName)
        } catch (_: Exception) {
            false
        }
    }

    private fun isLockTaskPermitted(): Boolean {
        return try {
            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
            dpm.isLockTaskPermitted(packageName)
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureLockTaskAllowlistedIfOwner() {
        try {
            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
            if (dpm.isDeviceOwnerApp(packageName) && !dpm.isLockTaskPermitted(packageName)) {
                val admin = ComponentName(this, KioskDeviceAdminReceiver::class.java)
                dpm.setLockTaskPackages(admin, arrayOf(packageName))
            }
        } catch (_: Exception) {
            // Ignored when not Device Owner
        }
    }

    private fun lockTaskStateString(): String {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            when (am.lockTaskModeState) {
                ActivityManager.LOCK_TASK_MODE_LOCKED -> "locked"
                ActivityManager.LOCK_TASK_MODE_PINNED -> "pinned"
                else -> "none"
            }
        } else {
            @Suppress("DEPRECATION")
            if (am.isInLockTaskMode) "pinned" else "none"
        }
    }

    private fun readAutoStartEnabled(): Boolean {
        val prefs = getSharedPreferences("thq_kiosk_boot", Context.MODE_PRIVATE)
        return prefs.getBoolean("auto_start_enabled", false)
    }

    private fun writeAutoStartEnabled(enabled: Boolean) {
        val prefs = getSharedPreferences("thq_kiosk_boot", Context.MODE_PRIVATE)
        prefs.edit().putBoolean("auto_start_enabled", enabled).apply()
    }

    private fun formatUidHex(bytes: ByteArray?): String {
        if (bytes == null || bytes.isEmpty()) return ""
        return bytes.joinToString("") { "%02X".format(it) }
    }

    private fun enableAndroidNfcReader() {
        val adapter = NfcAdapter.getDefaultAdapter(this) ?: return
        if (!adapter.isEnabled) return
        val flags = NfcAdapter.FLAG_READER_NFC_A or
            NfcAdapter.FLAG_READER_NFC_B or
            NfcAdapter.FLAG_READER_NFC_F or
            NfcAdapter.FLAG_READER_NFC_V or
            NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS
        adapter.enableReaderMode(this, { tag: Tag? ->
            val uidHex = formatUidHex(tag?.id)
            if (uidHex.isNotEmpty()) {
                runOnUiThread {
                    nfcChannel?.invokeMethod("onNfcTagRead", uidHex)
                }
            }
        }, flags, null)
        nfcReaderActive = true
    }

    private fun disableAndroidNfcReader() {
        if (!nfcReaderActive) return
        try {
            NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this)
        } catch (_: Exception) {
            // Safe cleanup if activity is already detaching
        } finally {
            nfcReaderActive = false
        }
    }

    override fun onPause() {
        disableAndroidNfcReader()
        super.onPause()
    }

    override fun onDestroy() {
        disableAndroidNfcReader()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, lockChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startLockTask" -> {
                        try {
                            ensureLockTaskAllowlistedIfOwner()
                            startLockTask()
                            val mode = lockTaskStateString()
                            result.success(
                                mapOf(
                                    "started" to (mode != "none"),
                                    "deviceOwner" to isDeviceOwner(),
                                    "lockTaskPermitted" to isLockTaskPermitted(),
                                    "mode" to mode,
                                    "autoStartEnabled" to readAutoStartEnabled(),
                                ),
                            )
                        } catch (e: Exception) {
                            result.error("LOCK_TASK_FAILED", e.message, null)
                        }
                    }
                    "stopLockTask" -> {
                        try {
                            stopLockTask()
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("UNLOCK_TASK_FAILED", e.message, null)
                        }
                    }
                    "isInLockTaskMode" -> {
                        result.success(lockTaskStateString() != "none")
                    }
                    "getStatus" -> {
                        val mode = lockTaskStateString()
                        result.success(
                            mapOf(
                                "lockTaskActive" to (mode != "none"),
                                "deviceOwner" to isDeviceOwner(),
                                "lockTaskPermitted" to isLockTaskPermitted(),
                                "mode" to mode,
                                "autoStartEnabled" to readAutoStartEnabled(),
                            ),
                        )
                    }
                    "setAutoStartEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        writeAutoStartEnabled(enabled)
                        result.success(enabled)
                    }
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(enabled)
                    }
                    else -> result.notImplemented()
                }
            }

        nfcChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, nfcChannelName)
        nfcChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "checkNfcStatus" -> {
                    val adapter = NfcAdapter.getDefaultAdapter(this)
                    result.success(
                        mapOf(
                            "supported" to (adapter != null),
                            "enabled" to (adapter?.isEnabled == true),
                        ),
                    )
                }
                "startReaderMode" -> {
                    val adapter = NfcAdapter.getDefaultAdapter(this)
                    if (adapter == null) {
                        result.success(mapOf("started" to false, "reason" to "unsupported"))
                    } else if (!adapter.isEnabled) {
                        result.success(mapOf("started" to false, "reason" to "disabled"))
                    } else {
                        try {
                            enableAndroidNfcReader()
                            result.success(mapOf("started" to true))
                        } catch (e: Exception) {
                            result.error("NFC_READER_FAILED", e.message, null)
                        }
                    }
                }
                "stopReaderMode" -> {
                    disableAndroidNfcReader()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }
}
