param(
    [string]$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path,
    [ValidateSet("apk", "appbundle", "both")]
    [string]$Format = "apk",
    [switch]$RequireReleaseSigning,
    [switch]$SkipChecks,
    [string]$OutputRoot = ""
)

$ErrorActionPreference = "Stop"
$kioskDir = Join-Path $ProjectRoot "apps\attendance_kiosk"
$androidDir = Join-Path $kioskDir "android"

function Test-ReleaseSigningConfigured {
    $propsPath = Join-Path $androidDir "key.properties"
    $props = @{}
    if (Test-Path $propsPath) {
        foreach ($line in Get-Content $propsPath) {
            if ($line -match '^\s*([^#=]+?)\s*=\s*(.+?)\s*$') {
                $props[$matches[1]] = $matches[2]
            }
        }
    }

    $storeFile = if (-not [string]::IsNullOrWhiteSpace($env:THQ_ANDROID_KEYSTORE_PATH)) { $env:THQ_ANDROID_KEYSTORE_PATH } else { $props["storeFile"] }
    $storePass = if (-not [string]::IsNullOrWhiteSpace($env:THQ_ANDROID_KEYSTORE_PASSWORD)) { $env:THQ_ANDROID_KEYSTORE_PASSWORD } else { $props["storePassword"] }
    $keyAlias = if (-not [string]::IsNullOrWhiteSpace($env:THQ_ATTENDANCE_KEY_ALIAS)) { $env:THQ_ATTENDANCE_KEY_ALIAS } else { $props["keyAlias"] }
    $keyPass = if (-not [string]::IsNullOrWhiteSpace($env:THQ_ATTENDANCE_KEY_PASSWORD)) { $env:THQ_ATTENDANCE_KEY_PASSWORD } else { $props["keyPassword"] }

    foreach ($v in @($storeFile, $storePass, $keyAlias, $keyPass)) {
        if ([string]::IsNullOrWhiteSpace($v) -or $v -match "CHANGE_ME|YOUR_USER") {
            return $false
        }
    }
    return (Test-Path $storeFile)
}

$hasReleaseSigning = Test-ReleaseSigningConfigured
if ($RequireReleaseSigning -and -not $hasReleaseSigning) {
    throw @"
Release signing is required but not configured for apps/attendance_kiosk.
1. Ensure %USERPROFILE%\.thq\keys\thq-mobile-release.jks contains alias 'thq-attendance-kiosk' (keytool -genkeypair ...).
2. Copy apps\attendance_kiosk\android\key.properties.example to apps\attendance_kiosk\android\key.properties (ignored by Git) OR set env vars:
   THQ_ANDROID_KEYSTORE_PATH, THQ_ANDROID_KEYSTORE_PASSWORD, THQ_ATTENDANCE_KEY_ALIAS, THQ_ATTENDANCE_KEY_PASSWORD.
"@
}

if (-not $SkipChecks) {
    Push-Location $kioskDir
    try {
        & flutter analyze lib test
        if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed." }
        & flutter test
        if ($LASTEXITCODE -ne 0) { throw "flutter test failed." }
    } finally {
        Pop-Location
    }
}

$prevReqEnv = $env:THQ_REQUIRE_RELEASE_SIGNING
if ($RequireReleaseSigning) {
    $env:THQ_REQUIRE_RELEASE_SIGNING = "true"
} else {
    $env:THQ_REQUIRE_RELEASE_SIGNING = "false"
}

try {
    Push-Location $kioskDir
    try {
        if ($Format -eq "apk" -or $Format -eq "both") {
            & flutter build apk --release
            if ($LASTEXITCODE -ne 0) { throw "flutter build apk --release failed." }
        }
        if ($Format -eq "appbundle" -or $Format -eq "both") {
            & flutter build appbundle --release
            if ($LASTEXITCODE -ne 0) { throw "flutter build appbundle --release failed." }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:THQ_REQUIRE_RELEASE_SIGNING = $prevReqEnv
}

$apkPath = Join-Path $kioskDir "build\app\outputs\flutter-apk\app-release.apk"
if (Test-Path $apkPath) {
    $hash = (Get-FileHash $apkPath -Algorithm SHA256).Hash
    Write-Output "APK: $apkPath"
    Write-Output "APK_SHA256: $hash"
    Write-Output ("SIGNING_MODE: " + $(if ($hasReleaseSigning) { "RELEASE_KEYSTORE" } else { "DEBUG_KEYSTORE_DEV_ONLY" }))

    $sdk = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, "$env:LOCALAPPDATA\Android\Sdk", "D:\Android\sdk") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if ($sdk -and (Test-Path (Join-Path $sdk "build-tools"))) {
        $bt = Get-ChildItem (Join-Path $sdk "build-tools") | Sort-Object Name -Descending | Select-Object -First 1
        $apksigner = Join-Path $bt.FullName "apksigner.bat"
        if (Test-Path $apksigner) {
            & $apksigner verify --print-certs $apkPath
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($OutputRoot)) {
        New-Item -ItemType Directory -Force -Path $OutputRoot | Out-Null
        $outApk = Join-Path $OutputRoot "thq-attendance-kiosk.apk"
        Copy-Item $apkPath $outApk -Force
        "$hash *thq-attendance-kiosk.apk" | Set-Content (Join-Path $OutputRoot "SHA256SUMS.txt") -Encoding UTF8
    }
}
