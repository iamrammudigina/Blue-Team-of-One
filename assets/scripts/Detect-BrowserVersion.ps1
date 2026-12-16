<#
.SYNOPSIS
    Intune Remediation - DETECTION script.
    Flags a device when an installed browser is below a minimum (fixed) version.

.DESCRIPTION
    Exit 0 = nothing to do (browser not installed, already fixed, or the fixed
             build is downloaded and only waiting for the browser to relaunch).
    Exit 1 = browser is below $MinVersion -> Intune runs the remediation script.

    Only machine-wide installs (Program Files) are checked. A device without the
    browser is never flagged, so assigning to All Devices does not install the
    browser anywhere new.

    Each output line shows in the remediation report's "detection output" column,
    so the report doubles as a version inventory.

.NOTES
    Run as SYSTEM, in 64-bit PowerShell, no signature check.
    For each new advisory, change $MinVersion (and $Browser if needed). That's it.
    Ground Truth - rammudigina.dev
#>

$Browser    = 'Chrome'                   # Chrome | Edge | Firefox
$MinVersion = [version]'159.0.8154.107'  # the fixed version from the advisory

$Targets = @{
    Chrome  = @{ Exe = 'Google\Chrome\Application\chrome.exe';  Pending = 'new_chrome.exe' }
    Edge    = @{ Exe = 'Microsoft\Edge\Application\msedge.exe'; Pending = 'new_msedge.exe' }
    Firefox = @{ Exe = 'Mozilla Firefox\firefox.exe';           Pending = $null }
}

function Get-FileVersion([string]$Path) {
    # Strip any suffix such as "esr" so the string casts cleanly to [version]
    $v = (Get-Item -LiteralPath $Path).VersionInfo.ProductVersion -replace '[^\d\.].*$', ''
    [version]$v
}

$t = $Targets[$Browser]
if (-not $t) { Write-Output "Unknown browser '$Browser'"; exit 0 }

$exe = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) |
    ForEach-Object { Join-Path $_ $t.Exe } |
    Where-Object { Test-Path -LiteralPath $_ } |
    Select-Object -First 1

if (-not $exe) { Write-Output "$Browser not installed"; exit 0 }

$ver = Get-FileVersion $exe
if ($ver -ge $MinVersion) { Write-Output "$Browser $ver OK"; exit 0 }

# Chromium browsers stage the new build next to the old one until the next relaunch
if ($t.Pending) {
    $pending = Join-Path (Split-Path $exe) $t.Pending
    if (Test-Path -LiteralPath $pending) {
        $pv = Get-FileVersion $pending
        if ($pv -ge $MinVersion) { Write-Output "$Browser $ver, $pv pending relaunch"; exit 0 }
    }
}

Write-Output "$Browser $ver below $MinVersion"
exit 1
