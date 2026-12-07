package com.thq.erp.attendance_kiosk

import android.app.admin.DeviceAdminReceiver
import android.content.Context
import android.content.Intent

/**
 * Enables Android Enterprise / MDM Device-Owner provisioning for managed Lock-Task mode:
 *   adb shell dpm set-device-owner com.thq.erp.attendance_kiosk/.KioskDeviceAdminReceiver
 */
class KioskDeviceAdminReceiver : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {
        super.onEnabled(context, intent)
    }
}
