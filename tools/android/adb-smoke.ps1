# Local Android smoke runner (PowerShell + adb only, no external runtime).
# Installs an APK (optional), launches MainActivity, waits, dumps logcat and
# searches for FATAL EXCEPTION / AndroidRuntime / OmniMusic / package lines.
# Local development helper only: not part of the app, CI, or cargo xtask.

[CmdletBinding()]
param(
    [string]$ApkPath = '',
    [string]$Package = 'dev.thodstein.omnimusic',
    [string]$Activity = '.MainActivity',
    [string]$Serial = '',
    [int]$WaitSeconds = 8,
    [switch]$NoLaunch,
    [switch]$NoInstall,
    [string]$LogDir = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Resolve-Adb {
    $candidates = @()
    if ($env:ANDROID_HOME) { $candidates += (Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe') }
    if ($env:ANDROID_SDK_ROOT) { $candidates += (Join-Path $env:ANDROID_SDK_ROOT 'platform-tools\adb.exe') }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw 'adb not found. Set ANDROID_HOME / ANDROID_SDK_ROOT or add platform-tools to PATH.'
}

$script:Adb = Resolve-Adb

function Invoke-Adb {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$AllowFailure
    )
    $cmdArgs = @()
    if ($Serial) { $cmdArgs += @('-s', $Serial) }
    $cmdArgs += $Arguments
    $output = & $script:Adb @cmdArgs 2>&1
    $code = $LASTEXITCODE
    if (($code -ne 0) -and (-not $AllowFailure)) {
        $text = ($output | Out-String).Trim()
        throw ("adb {0} failed (exit {1}): {2}" -f ($Arguments -join ' '), $code, $text)
    }
    return [pscustomobject]@{ ExitCode = $code; Output = @($output) }
}

Write-Host "adb: $script:Adb"
$devices = Invoke-Adb -Arguments @('devices', '-l')
$deviceLines = @()
foreach ($line in $devices.Output) {
    $text = [string]$line
    Write-Host "  $text"
    if ($text -match '^List of devices') { continue }
    if ($text -match '\sdevice(\s|$)') { $deviceLines += $text }
}
if ($Serial) {
    $serialPattern = '^' + [regex]::Escape($Serial) + '\s'
    $found = @($deviceLines | Where-Object { $_ -match $serialPattern })
    if ($found.Count -eq 0) {
        throw "Device '$Serial' is not connected/authorized (see adb devices -l)."
    }
} elseif ($deviceLines.Count -eq 0) {
    throw 'No authorized Android device/emulator found (see adb devices -l).'
} elseif ($deviceLines.Count -gt 1) {
    throw 'Multiple devices connected; pass -Serial <serial>.'
} else {
    $Serial = ($deviceLines[0] -split '\s+')[0]
    Write-Host "Using device: $Serial"
}

if ($ApkPath) {
    if (-not (Test-Path -LiteralPath $ApkPath)) { throw "APK not found: $ApkPath" }
    if (-not $NoInstall) {
        $resolvedApk = (Resolve-Path -LiteralPath $ApkPath).Path
        Write-Host "Installing $resolvedApk ..."
        $install = Invoke-Adb -Arguments @('install', '-r', $resolvedApk) -AllowFailure
        $installText = ($install.Output | Out-String)
        Write-Host $installText.Trim()
        if (($install.ExitCode -ne 0) -or ($installText -match '(?m)^Failure')) {
            throw "adb install failed: $($installText.Trim())"
        }
    }
}

if (-not $NoLaunch) {
    Write-Host "Launching $Package/$Activity ..."
    $null = Invoke-Adb -Arguments @('shell', 'am', 'force-stop', $Package) -AllowFailure
    $start = Invoke-Adb -Arguments @('shell', 'am', 'start', '-W', '-n', "$Package/$Activity") -AllowFailure
    $startText = ($start.Output | Out-String)
    Write-Host $startText.Trim()
    if (($start.ExitCode -ne 0) -or ($startText -match '(?m)^Error')) {
        throw "am start failed: $($startText.Trim())"
    }
}

if ($WaitSeconds -gt 0) {
    Write-Host "Waiting ${WaitSeconds}s ..."
    Start-Sleep -Seconds $WaitSeconds
}

if (-not $LogDir) { $LogDir = Join-Path $env:TEMP 'OmniMusic-adb' }
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
$logFile = Join-Path $LogDir ("smoke-{0}-{1}.log" -f $Package, $stamp)

$logcat = Invoke-Adb -Arguments @('logcat', '-d', '-v', 'threadtime')
$pattern = 'FATAL EXCEPTION|AndroidRuntime|OmniMusic|' + [regex]::Escape($Package)
$lines = @()
foreach ($item in $logcat.Output) {
    $line = [string]$item
    if ($line -match $pattern) { $lines += $line }
}
Set-Content -LiteralPath $logFile -Value $lines -Encoding UTF8
$fatal = @($lines | Where-Object { $_ -match 'FATAL EXCEPTION' })

Write-Host ("Saved {0} matching log line(s) to {1}" -f $lines.Count, $logFile)
Write-Host ("FATAL EXCEPTION lines: {0}" -f $fatal.Count)
if ($fatal.Count -gt 0) {
    foreach ($line in $fatal) { Write-Host "  $line" }
    Write-Host 'adb-smoke: FAILED (crash detected)'
    exit 1
}
Write-Host 'adb-smoke: OK'
exit 0
