# Embedded in Studio. Never read an update script from the download directory.
$ErrorActionPreference = 'Stop'
$installer = $env:HOLODISC_SAVED_INSTALLER
$studio = $env:HOLODISC_STUDIO
$kind = $env:HOLODISC_INSTALLER_KIND
$parent = [Diagnostics.Process]::GetProcessById([int]$env:HOLODISC_PARENT_PID)
$null = $parent.Handle

function Assert-Publisher([string]$path) {
    $sig = Microsoft.PowerShell.Security\Get-AuthenticodeSignature -LiteralPath $path
    if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or
        !$sig.SignerCertificate -or !$sig.TimeStamperCertificate -or
        $sig.SignerCertificate.GetNameInfo('SimpleName', $false) -cne 'Divine Inside LLC') {
        throw 'verification_failed'
    }
}

# Keep the verified file locked against replacement through installer exit.
$lock = [IO.File]::Open($installer, 'Open', 'Read', 'Read')
try {
    if ($kind -notin 'msi','exe' -or [IO.Path]::GetExtension($installer) -ne ('.' + $kind)) {
        throw 'verification_failed'
    }
    $hash = Microsoft.PowerShell.Utility\Get-FileHash -InputStream $lock -Algorithm SHA256
    if ($hash.Hash -cne $env:HOLODISC_INSTALLER_SHA) { throw 'verification_failed' }
    Assert-Publisher $installer
    $folder = [IO.Path]::GetDirectoryName($studio)
    $backup = @{}
    # Never allow an installer to close a second Studio or an MCP session.
    function Test-InUse {
        foreach ($name in 'holodisc-desktop','holodisc-mcp') {
            foreach ($process in [Diagnostics.Process]::GetProcessesByName($name)) {
                if ($process.Id -ne $parent.Id) { return $true }
            }
        }
        return $false
    }
    if (Test-InUse) { [Console]::Write('INUSE'); exit 1 }
    # Windows Installer has transactional rollback. NSIS can remove the old
    # binaries first, so keep signed recovery copies in this process only.
    if ($kind -eq 'exe') {
        foreach ($file in @($studio, [IO.Path]::Combine($folder, 'holodisc-mcp.exe'))) {
            Assert-Publisher $file
            $backup[$file] = [IO.File]::ReadAllBytes($file)
        }
    } else {
        Assert-Publisher $studio
    }
    [Console]::Write('READY')
    if ([Console]::ReadLine() -cne 'INSTALL' -or !$parent.WaitForExit(60000)) { exit 1 }

    try {
        if (Test-InUse) { throw 'busy' }
        # Use passive progress, retain UAC and SmartScreen, and let this helper
        # own the sole restart. No MSI AUTOLAUNCHAPP property or NSIS /R flag.
        if ($kind -eq 'msi') {
            $msi = [IO.Path]::Combine([Environment]::SystemDirectory, 'msiexec.exe')
            $parameters = '/i ' + [char]34 + $installer + [char]34 + ' /passive /norestart'
            $setup = Start-Process -FilePath $msi -ArgumentList $parameters -Verb RunAs -PassThru
        } else {
            $setup = Start-Process -FilePath $installer -ArgumentList '/P /UPDATE' -Verb Open -PassThru
        }
        $setup.WaitForExit()
        if ($setup.ExitCode -notin 0,3010) { throw 'install_failed' }
        Assert-Publisher $studio
        Assert-Publisher ([IO.Path]::Combine($folder, 'holodisc-mcp.exe'))
    } catch {
        foreach ($file in $backup.Keys) {
            if (![IO.File]::Exists($file) -or
                (Get-FileHash -LiteralPath $file).Hash -ne (Get-FileHash -InputStream ([IO.MemoryStream]::new($backup[$file]))).Hash) {
                [IO.Directory]::CreateDirectory($folder) | Out-Null
                [IO.File]::WriteAllBytes($file, $backup[$file])
            }
        }
        Assert-Publisher $studio
    }
    if (![Diagnostics.Process]::GetProcessesByName('holodisc-desktop').Length) {
        Start-Process -FilePath $studio -WorkingDirectory $folder
    }
} finally {
    $lock.Dispose()
}
