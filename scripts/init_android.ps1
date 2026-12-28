# Generate android/ (if missing), set app label and install permission.
# Pure ASCII: Windows PowerShell 5.1 reads .ps1 as ANSI, non-ASCII breaks parsing.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\init_android.ps1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (Test-Path .\android) {
    Write-Host 'android/ already exists, skip generating.' -ForegroundColor Yellow
} else {
    if (Test-Path .\_tmp) { Remove-Item -Recurse -Force .\_tmp }
    Write-Host 'Generating android/ ...' -ForegroundColor Cyan
    flutter create --platforms=android --org com.xiaoman --project-name xiaoman _tmp
    Copy-Item -Recurse _tmp\android .\android
    Remove-Item -Recurse -Force _tmp
}

$manifest = Join-Path $root 'android\app\src\main\AndroidManifest.xml'
if (-not (Test-Path $manifest)) {
    Write-Host "manifest not found: $manifest" -ForegroundColor Red
    exit 1
}

$text = [System.IO.File]::ReadAllText($manifest)

# 0x5C0F = Xiao, 0x6EE1 = Man
$label = 'android:label="' + [char]0x5C0F + [char]0x6EE1 + '"'
if ($text -match 'android:label="xiaoman"') {
    $text = $text.Replace('android:label="xiaoman"', $label)
    Write-Host 'App label updated.' -ForegroundColor Green
}

if ($text -notmatch 'android.permission.INTERNET') {
    $text = [regex]::Replace(
        $text,
        '(<manifest[^>]*>\r?\n)',
        "`$1    <uses-permission android:name=`"android.permission.INTERNET`" />`r`n",
        1)
    Write-Host 'Internet permission added.' -ForegroundColor Green
}

if ($text -notmatch 'REQUEST_INSTALL_PACKAGES') {
    $text = [regex]::Replace(
        $text,
        '(<manifest[^>]*>\r?\n)',
        "`$1    <uses-permission android:name=`"android.permission.REQUEST_INSTALL_PACKAGES`" />`r`n",
        1)
    Write-Host 'Install permission added.' -ForegroundColor Green
}

if ($text -notmatch '<queries>') {
    $text = $text.Replace(
        '</manifest>',
        "    <queries>`r`n        <intent>`r`n            <action android:name=`"android.intent.action.VIEW`" />`r`n            <data android:mimeType=`"application/vnd.android.package-archive`" />`r`n        </intent>`r`n    </queries>`r`n</manifest>")
    Write-Host 'Package queries added.' -ForegroundColor Green
}

# --- Launcher icon switch: two activity-alias entries (D1 dark / D3 light) ---
# Keep this block ASCII only: PS 5.1 reads .ps1 as ANSI, so the Chinese label is
# built from char codes instead of being written literally.
if ($text -notmatch 'activity-alias') {
    $text = [regex]::Replace(
        $text,
        '(?s)\s*<intent-filter>\s*<action android:name="android.intent.action.MAIN"\s*/>\s*<category android:name="android.intent.category.LAUNCHER"\s*/>\s*</intent-filter>',
        '')

    $aliasLabel = 'android:label="' + [char]0x5C0F + [char]0x6EE1 + '"'
    $aliases = @"
        <activity-alias
            android:name=".LauncherD1"
            android:enabled="true"
            android:exported="true"
            android:icon="@mipmap/ic_launcher"
            android:roundIcon="@mipmap/ic_launcher_round"
            $aliasLabel
            android:targetActivity=".MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity-alias>
        <activity-alias
            android:name=".LauncherD3"
            android:enabled="false"
            android:exported="true"
            android:icon="@mipmap/ic_launcher_d3"
            android:roundIcon="@mipmap/ic_launcher_d3_round"
            $aliasLabel
            android:targetActivity=".MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity-alias>

"@
    $text = $text.Replace('</application>', $aliases + '    </application>')
    Write-Host 'Launcher icon switch installed.' -ForegroundColor Green
}

# --- Daily reminder: notifications + exact alarm + boot receiver ---
$extraPerms = @(
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.SCHEDULE_EXACT_ALARM',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'android.permission.SYSTEM_ALERT_WINDOW'
)
foreach ($p in $extraPerms) {
    if ($text -notmatch [regex]::Escape($p)) {
        $text = [regex]::Replace(
            $text,
            '(<manifest[^>]*>\r?\n)',
            "`$1    <uses-permission android:name=`"$p`" />`r`n",
            1)
        Write-Host ("Permission added: " + $p) -ForegroundColor Green
    }
}

if ($text -notmatch 'ReminderReceiver') {
    $reminder = @"
        <receiver
            android:name=".ReminderReceiver"
            android:exported="false" />
        <receiver
            android:name=".BootReceiver"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED" />
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED" />
            </intent-filter>
        </receiver>

"@
    $text = $text.Replace('</application>', $reminder + '    </application>')
    Write-Host 'Reminder receivers installed.' -ForegroundColor Green
}

# --- Automatic bookkeeping: accessibility service (reads payment result screens) ---
# Legacy notification-listener / foreground-service declarations get removed here.
$text = [regex]::Replace($text, '(?s)\s*<service\s+android:name="\.AutoBillListenerService"[^>]*>.*?</service>', "`r`n")
$text = [regex]::Replace($text, '(?s)\s*<service\s+android:name="\.AutoBookService"[^>]*>.*?</service>', "`r`n")
$text = $text.Replace('    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />' + "`r`n", '')
$text = $text.Replace('    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />' + "`r`n", '')

if ($text -notmatch 'AutoBookAccessibilityService') {
    $acc = @"
        <service
            android:name=".AutoBookAccessibilityService"
            android:exported="false"
            android:label="@string/auto_book_name"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data
                android:name="android.accessibilityservice"
                android:resource="@xml/auto_book_accessibility" />
        </service>

"@
    $text = $text.Replace('</application>', $acc + '    </application>')
    Write-Host 'Accessibility service installed.' -ForegroundColor Green
}

# --- Automatic bookkeeping: transparent Flutter activity for the record sheet ---
if ($text -notmatch 'AutoRecordActivity') {
    $rec = @"
        <activity
            android:name=".AutoRecordActivity"
            android:exported="false"
            android:launchMode="singleTop"
            android:taskAffinity=""
            android:excludeFromRecents="true"
            android:theme="@style/AutoRecordTheme"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize" />

"@
    $text = $text.Replace('</application>', $rec + '    </application>')
    Write-Host 'AutoRecordActivity installed.' -ForegroundColor Green
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($manifest, $text, $utf8NoBom)

# The launcher-icon switch needs custom Kotlin; android/ is generated, so keep
# the source under scripts/android/ and copy it in every time.
$kotlinSrc = Join-Path $root 'scripts\android'
$kotlinDst = Join-Path $root 'android\app\src\main\kotlin\com\xiaoman\xiaoman'
if (Test-Path $kotlinSrc) {
    New-Item -ItemType Directory -Force -Path $kotlinDst | Out-Null
    Copy-Item (Join-Path $kotlinSrc '*.kt') $kotlinDst -Force
    foreach ($name in @('AutoBookService.kt')) {
        $stale = Join-Path $kotlinDst $name
        if (Test-Path $stale) {
            Remove-Item $stale -Force
            Write-Host ("Stale " + $name + " removed.") -ForegroundColor Yellow
        }
    }
    Write-Host ("Kotlin sources installed: " + (Get-ChildItem $kotlinDst -Filter *.kt).Count) -ForegroundColor Green
}

# Replace launcher icons (assets/icon/res -> android/app/src/main/res)
$resSrc = Join-Path $root 'assets\icon\res'
$resDst = Join-Path $root 'android\app\src\main\res'
if (Test-Path $resSrc) {
    Get-ChildItem $resSrc -Directory | ForEach-Object {
        $target = Join-Path $resDst $_.Name
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        Copy-Item (Join-Path $_.FullName '*') $target -Force -Recurse
    }
    Write-Host 'App icon updated.' -ForegroundColor Green
}

# --- Automatic bookkeeping resources: accessibility config + strings ---
$accResSrc = Join-Path $root 'scripts\android\res'
if (Test-Path $accResSrc) {
    $xmlSrc = Join-Path $accResSrc 'xml'
    if (Test-Path $xmlSrc) {
        $xmlDst = Join-Path $resDst 'xml'
        New-Item -ItemType Directory -Force -Path $xmlDst | Out-Null
        Copy-Item (Join-Path $xmlSrc '*') $xmlDst -Force
    }
    $strSrc = Join-Path $accResSrc 'values\strings.xml'
    if (Test-Path $strSrc) {
        $strDst = Join-Path $resDst 'values\strings.xml'
        $add = [System.IO.File]::ReadAllText($strSrc)
        $add = [regex]::Replace($add, '<\?xml[^>]*\?>', '')
        $add = $add.Replace('<resources>', '').Replace('</resources>', '')
        if (Test-Path $strDst) {
            $cur = [System.IO.File]::ReadAllText($strDst)
            if ($cur -notmatch 'auto_book_name') {
                $merged = $cur.Replace('</resources>', $add + '</resources>')
                [System.IO.File]::WriteAllText($strDst, $merged, $utf8NoBom)
            }
        } else {
            [System.IO.File]::WriteAllText($strDst, '<resources>' + $add + '</resources>', $utf8NoBom)
        }
    }
    $styleSrc = Join-Path $accResSrc 'values\styles.xml'
    if (Test-Path $styleSrc) {
        $styleDst = Join-Path $resDst 'values\styles.xml'
        $add = [System.IO.File]::ReadAllText($styleSrc)
        $add = [regex]::Replace($add, '<\?xml[^>]*\?>', '')
        $add = $add.Replace('<resources>', '').Replace('</resources>', '')
        if (Test-Path $styleDst) {
            $cur = [System.IO.File]::ReadAllText($styleDst)
            if ($cur -notmatch 'AutoRecordTheme') {
                $merged = $cur.Replace('</resources>', $add + '</resources>')
                [System.IO.File]::WriteAllText($styleDst, $merged, $utf8NoBom)
            }
        }
    }
    Write-Host 'Accessibility resources installed.' -ForegroundColor Green
}

Write-Host ''
Write-Host 'Next:' -ForegroundColor Cyan
Write-Host '  flutter pub get'
Write-Host '  flutter run'
