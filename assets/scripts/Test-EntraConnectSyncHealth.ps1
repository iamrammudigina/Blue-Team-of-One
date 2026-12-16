<#
.SYNOPSIS
    Interactive: pre- and post-upgrade checks for a Microsoft Entra Connect Sync server,
    saved to a timestamped evidence file.

.DESCRIPTION
    Run it before and after an in-place Entra Connect Sync upgrade. It prompts for the phase.

    Both phases record:
      - Host name, sync engine version (miiserver.exe) and every installed Entra Connect component
      - Auto-upgrade state
      - Scheduler: SyncCycleEnabled, SchedulerSuspended, StagingModeEnabled, SyncCycleInProgress
      - Connector run status (empty = idle) and the connector list (name, type)
      - ADSync and AzureADConnectHealthAgent service status

    Pre phase also:
      - Records LocalDB size (ADSync.mdf)
      - Exports the server configuration (Get-ADSyncServerConfiguration) to a NEW timestamped
        folder and counts the files (0 files = export failed, do not upgrade)

    Post phase also:
      - Optionally compares against a version you expect (e.g. the fixed build)
      - Waits until no connector is busy, then starts a delta sync and records the result
      - Optionally restarts AzureADConnectHealthAgent so Connect Health in the portal refreshes

    Everything goes to the console and to C:\Temp\EntraConnect-<Phase>-<host>-<yyyyMMdd-HHmm>.txt
    for the change ticket.

    Requirements:
      - Windows PowerShell 5.1 (the ADSync module will not load in PowerShell 7:
        NetNamedPipeBinding error)
      - Elevated window ("Run as administrator"), or you get Access denied / COM 80070005
      - Your account in the local ADSyncAdmins group. Don't borrow a colleague's session.

.PARAMETER Phase
    Pre or Post. Prompted if omitted.

.PARAMETER ExpectedVersion
    Post phase: the version the sync engine should be on after the upgrade. Prompted (blank = skip).

.PARAMETER OutFolder
    Where the evidence file and config export go. Default C:\Temp.

.EXAMPLE
    .\Test-EntraConnectSyncHealth.ps1
    Prompts for everything.

.EXAMPLE
    .\Test-EntraConnectSyncHealth.ps1 -Phase Post -ExpectedVersion 2.6.92.0

.NOTES
    If the upgrade wizard's cloud sign-in fails (0x80090311, "Device TPM problem", "No authority
    could be contacted"):
      1. Relaunch the wizard with:
         & "C:\Program Files\Microsoft Azure Active Directory Connect\AzureADConnect.exe" /InteractiveAuth
      2. Run dsregcmd /status. If AzureAdPrt / WamDefaultSet show ERROR, look at the Entra device
         object. Hybrid join is not supported on domain controllers. A DC stuck at Registered
         "Pending" breaks the wizard's sign-in. With approval: dsregcmd /leave (the server stays
         domain-joined), then rerun the wizard and delete the stale device object later.
    The wizard needs Hybrid Identity Administrator (preferred) or Global Administrator in the
    cloud. On-prem Domain Admin is not enough.
#>
[CmdletBinding()]
param(
    [ValidateSet('Pre','Post')][string]$Phase,
    [string]$ExpectedVersion,
    [string]$OutFolder = 'C:\Temp'
)

# --- Guards -------------------------------------------------------------------
if ($PSVersionTable.PSEdition -eq 'Core') {
    Write-Host "This needs Windows PowerShell 5.1. ADSync does not load in PowerShell 7. Open 'Windows PowerShell' as administrator." -ForegroundColor Red
    return
}
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Not elevated. Right-click Windows PowerShell > Run as administrator, then run this again." -ForegroundColor Red
    return
}

if (-not $Phase) {
    do { $Phase = (Read-Host "Phase - Pre or Post").Trim() } until ($Phase -in 'Pre','Post')
}
if ($Phase -eq 'Post' -and -not $PSBoundParameters.ContainsKey('ExpectedVersion')) {
    $ExpectedVersion = (Read-Host "Expected sync engine version after upgrade (blank = skip)").Trim()
}

if (-not (Test-Path $OutFolder)) { New-Item -ItemType Directory -Path $OutFolder -Force | Out-Null }
$stamp   = Get-Date -Format 'yyyyMMdd-HHmm'
$hostN   = $env:COMPUTERNAME
$outFile = Join-Path $OutFolder "EntraConnect-$Phase-$hostN-$stamp.txt"

function Log {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    Add-Content -Path $outFile -Value $Text
}
function LogObj { param($Obj) $s = ($Obj | Out-String).TrimEnd(); if ($s) { Write-Host $s; Add-Content -Path $outFile -Value $s } }

Log "Entra Connect Sync $Phase-check | $hostN | $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz') | run by $env:USERDOMAIN\$env:USERNAME" 'Cyan'

try { Import-Module ADSync -ErrorAction Stop }
catch {
    Log "Could not load the ADSync module: $($_.Exception.Message)" 'Red'
    Log "Check that this is the sync server and that your account is in ADSyncAdmins." 'Yellow'
    return
}

# --- Version -------------------------------------------------------------------
$miiPath = 'C:\Program Files\Microsoft Azure AD Sync\Bin\miiserver.exe'   # "Azure AD Sync" with spaces
$version = $null
if (Test-Path $miiPath) { $version = (Get-Item $miiPath).VersionInfo.FileVersion }
Log "`n== Sync engine version: $version" 'Cyan'
LogObj (Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object DisplayName -match 'Entra Connect|Azure AD Connect' |
        Select-Object DisplayName, DisplayVersion | Sort-Object DisplayName)

# --- Auto-upgrade --------------------------------------------------------------
Log "`n== Auto-upgrade" 'Cyan'
try { LogObj (Get-ADSyncAutoUpgrade -Detail -ErrorAction Stop) }
catch { Log "Get-ADSyncAutoUpgrade failed: $($_.Exception.Message) (usually not elevated / not in ADSyncAdmins)" 'Yellow' }
Log "Note: 'Enabled' only means Microsoft can push builds it selects. It does not mean this build is current." 'DarkGray'

# --- Scheduler -----------------------------------------------------------------
Log "`n== Scheduler" 'Cyan'
$sch = Get-ADSyncScheduler
LogObj ($sch | Select-Object SyncCycleEnabled, SchedulerSuspended, StagingModeEnabled, SyncCycleInProgress, NextSyncCyclePolicyType, NextSyncCycleStartTimeInUTC)
if (-not $sch.SyncCycleEnabled)  { Log "WARNING: SyncCycleEnabled is False" 'Yellow' }
if ($sch.SchedulerSuspended)     { Log "WARNING: scheduler is suspended" 'Yellow' }
if ($sch.StagingModeEnabled)     { Log "NOTE: this server is in staging mode" 'Yellow' }

# --- Connectors ----------------------------------------------------------------
Log "`n== Connector run status (empty = idle)" 'Cyan'
LogObj (Get-ADSyncConnectorRunStatus)
Log "`n== Connectors" 'Cyan'
LogObj (Get-ADSyncConnector | Select-Object Name, Type)

# --- Services ------------------------------------------------------------------
Log "`n== Services" 'Cyan'
LogObj (Get-Service ADSync, AzureADConnectHealthAgent -ErrorAction SilentlyContinue | Select-Object Name, Status)

if ($Phase -eq 'Pre') {
    # --- DB size -----------------------------------------------------------------
    $mdf = 'C:\Program Files\Microsoft Azure AD Sync\Data\ADSync2019\ADSync.mdf'
    if (Test-Path $mdf) { Log ("`n== LocalDB size: {0:N2} GB" -f ((Get-Item $mdf).Length / 1GB)) 'Cyan' }
    else { Log "`n== LocalDB file not at the default path (may use full SQL)" 'Yellow' }

    # --- Config export (always a new folder; re-using one gives Access denied) ----
    $exp = Join-Path $OutFolder "EntraConnect-PreUpgrade-$hostN-$stamp"
    Log "`n== Exporting server configuration to $exp" 'Cyan'
    try {
        Get-ADSyncServerConfiguration -Path $exp -ErrorAction Stop
        $count = (Get-ChildItem $exp -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count
        if ($count -gt 0) { Log "Export OK: $count files" 'Green' }
        else { Log "Export produced 0 files. Check the path and permissions, and do NOT upgrade yet." 'Red' }
    }
    catch { Log "Export failed: $($_.Exception.Message)" 'Red' }

    Log "`nPre-check done. Record the Connect Health sync-error count in the portal as the baseline." 'Green'
}
else {
    # --- Version check -------------------------------------------------------------
    if ($ExpectedVersion) {
        if ($version -eq $ExpectedVersion) { Log "`nVersion matches expected ($ExpectedVersion)" 'Green' }
        else { Log "`nVersion is $version, expected $ExpectedVersion" 'Red' }
    }

    # --- Delta sync after idle -----------------------------------------------------
    $go = Read-Host "`nStart a delta sync now? (Y/N)"
    if ($go -match '^[Yy]') {
        $waited = 0
        while ((Get-ADSyncConnectorRunStatus) -and $waited -lt 900) {
            Write-Host "A connector is busy (the wizard often starts a sync itself). Waiting 30s..." -ForegroundColor Yellow
            Start-Sleep -Seconds 30; $waited += 30
        }
        if (Get-ADSyncConnectorRunStatus) {
            Log "Still busy after 15 minutes. Skipping the delta sync; check Synchronization Service Manager." 'Yellow'
        }
        else {
            try { LogObj (Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop) }
            catch { Log "Delta sync failed to start: $($_.Exception.Message)" 'Red' }
        }
    }

    # --- Health agent --------------------------------------------------------------
    $hr = Read-Host "Restart AzureADConnectHealthAgent so Connect Health refreshes? (Y/N)"
    if ($hr -match '^[Yy]') {
        try {
            Restart-Service AzureADConnectHealthAgent -ErrorAction Stop
            LogObj (Get-Service AzureADConnectHealthAgent | Select-Object Name, Status)
        }
        catch { Log "Restart failed: $($_.Exception.Message)" 'Yellow' }
    }

    Log "`nPost-check done. In the portal, Connect Health should show the new version and no new sync errors over the baseline." 'Green'
}

Log "`nEvidence saved: $outFile" 'Cyan'
