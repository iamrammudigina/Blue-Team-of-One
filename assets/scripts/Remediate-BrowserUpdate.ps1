<#
.SYNOPSIS
    Intune Remediation - REMEDIATION script.
    Downloads the vendor's current enterprise MSI, checks its signature, and
    installs it silently over the existing browser.

.DESCRIPTION
    Runs only on devices the detection script flagged (browser installed and
    below the minimum version). The links below always serve the vendor's
    latest stable build, so this script never needs changing between advisories.

    If the browser is open, the MSI stages the new build and it applies on the
    next relaunch. Pair this with a forced-relaunch policy (Chrome/Edge:
    RelaunchNotification = Required) so "installed" becomes "running".

.NOTES
    Run as SYSTEM, in 64-bit PowerShell, no signature check.
    Test the Edge and Firefox links on one device before wide use; check them
    against the vendor's enterprise download page. For Firefox ESR estates,
    use Mozilla's ESR MSI link instead.
    Ground Truth - rammudigina.dev
#>

$Browser = 'Chrome'   # Chrome | Edge | Firefox (must match the detection script)

$Sources = @{
    Chrome  = @{ Url    = 'https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi'
                 Signer = 'Google LLC' }
    Edge    = @{ Url    = 'https://go.microsoft.com/fwlink/?LinkID=2093437'
                 Signer = 'Microsoft Corporation' }
    Firefox = @{ Url    = 'https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win64&lang=en-US'
                 Signer = 'Mozilla Corporation' }
}

$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is far faster without the progress bar
$s   = $Sources[$Browser]
$msi = Join-Path $env:TEMP "$Browser-enterprise-x64.msi"

try {
    Invoke-WebRequest -Uri $s.Url -OutFile $msi -UseBasicParsing

    # Never install an MSI the vendor didn't sign
    $sig = Get-AuthenticodeSignature -FilePath $msi
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch [regex]::Escape($s.Signer)) {
        Write-Output "Signature check failed: $($sig.Status) $($sig.SignerCertificate.Subject)"
        exit 1
    }

    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
    if ($p.ExitCode -in 0, 1641, 3010) {
        Write-Output "$Browser MSI installed, exit $($p.ExitCode)"
        exit 0
    }
    Write-Output "$Browser MSI failed, exit $($p.ExitCode)"
    exit 1
}
catch {
    Write-Output "Error: $($_.Exception.Message)"
    exit 1
}
finally {
    Remove-Item -LiteralPath $msi -Force -ErrorAction SilentlyContinue
}
