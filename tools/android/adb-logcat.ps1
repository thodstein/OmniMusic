# Local logcat helper (PowerShell + adb only, no external runtime).
# Dumps or follows logcat filtered by FATAL EXCEPTION / AndroidRuntime / OmniMusic / package,
# or by a custom regular expression. Local development helper only.

[CmdletBinding()]
param(
    [string]$Serial = '',
    [string]$Package = 'dev.thodstein.omnimusic',
    [int]$Lines = 400,
    [switch]$All,
    [string]$Filter = '',
    [string]$OutputPath = '',
    [switch]$Clear,
    [switch]$Follow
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

$adb = Resolve-Adb

function Invoke-Adb {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    $cmdArgs = @()
    if ($Serial) { $cmdArgs += @('-s', $Serial) }
    $cmdArgs += $Arguments
    & $adb @cmdArgs
    if ($LASTEXITCODE -ne 0) {
        throw ("adb {0} failed (exit {1})" -f ($Arguments -join ' '), $LASTEXITCODE)
    }
}

if ($Filter) {
    $pattern = $Filter
} elseif ($All) {
    $pattern = ''
} else {
    $pattern = 'FATAL EXCEPTION|AndroidRuntime|OmniMusic|' + [regex]::Escape($Package)
}
if ($pattern) {
    # Fail fast on an invalid regular expression.
    $null = [regex]::new($pattern)
}

$writer = $null
if ($OutputPath) {
    $parent = Split-Path -Parent $OutputPath
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $writer = New-Object System.IO.StreamWriter($OutputPath, $true, (New-Object System.Text.UTF8Encoding($false)))
}

try {
    if ($Clear) {
        Write-Host 'Clearing logcat buffer ...'
        Invoke-Adb -Arguments @('logcat', '-c')
    }

    if ($Follow) {
        if ($pattern) {
            Write-Host "Following logcat with filter: $pattern (Ctrl+C to stop)"
        } else {
            Write-Host 'Following logcat without filter (Ctrl+C to stop)'
        }
        $cmdArgs = @()
        if ($Serial) { $cmdArgs += @('-s', $Serial) }
        $cmdArgs += @('logcat', '-v', 'threadtime')
        & $adb @cmdArgs | ForEach-Object {
            $line = [string]$_
            if ((-not $pattern) -or ($line -match $pattern)) {
                Write-Output $line
                if ($writer) {
                    $writer.WriteLine($line)
                    $writer.Flush()
                }
            }
        }
    } else {
        $cmdArgs = @()
        if ($Serial) { $cmdArgs += @('-s', $Serial) }
        $cmdArgs += @('logcat', '-d', '-v', 'threadtime')
        if ($Lines -gt 0) { $cmdArgs += @('-t', [string]$Lines) }
        $raw = & $adb @cmdArgs
        if ($LASTEXITCODE -ne 0) {
            throw ("adb logcat failed (exit {0})" -f $LASTEXITCODE)
        }
        $total = 0
        $matched = 0
        foreach ($item in $raw) {
            $total++
            $line = [string]$item
            if ($pattern -and ($line -notmatch $pattern)) { continue }
            Write-Output $line
            if ($writer) { $writer.WriteLine($line) }
            $matched++
        }
        Write-Host ("Matched {0} line(s) of {1}; lines={2}." -f $matched, $total, $Lines)
    }
} finally {
    if ($writer) { $writer.Dispose() }
}
