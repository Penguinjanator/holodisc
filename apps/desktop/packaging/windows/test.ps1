$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/build.ps1"

function Assert-Rejected([scriptblock]$Run, [string]$Expected) {
    try { & $Run } catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected failure: $Expected"
}

$env:WINDOWS_SIGNING_ENDPOINT = ''
Assert-Rejected { Build-Installers } 'Missing WINDOWS_SIGNING_ENDPOINT*'
$env:WINDOWS_SIGNING_ENDPOINT = 'https://eus.codesigning.azure.net'
$env:WINDOWS_SIGNING_ACCOUNT = 'example'
$env:WINDOWS_SIGNING_PROFILE = 'public-test'
$env:WINDOWS_SIGNING_PUBLISHER = 'Example Publisher'
$dir = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
try {
    $path = New-SigningConfig $dir.FullName 'C:\SDK files\signtool.exe' 'C:\Signing tools\client.dll'
    $command = (Get-Content $path -Raw | ConvertFrom-Json).bundle.windows.signCommand
    $metadata = Get-Content (Join-Path $dir.FullName 'metadata.json') -Raw | ConvertFrom-Json
    if ($command.args[-1] -ne '%1' -or $command.args -notcontains '/tr' -or
        $command.args -notcontains 'C:\Signing tools\client.dll' -or
        $metadata.CertificateProfileName -ne 'public-test') { throw 'Incorrect signing config' }
    $cert = [pscustomobject]@{}
    $cert | Add-Member ScriptMethod GetNameInfo { 'Example Publisher' }
    $sig = [pscustomobject]@{ Status = 'Valid'; SignerCertificate = $cert; TimeStamperCertificate = $cert }
    Assert-Publisher $sig 'Example Publisher' sample.exe
    Assert-Rejected { Assert-Publisher $sig 'Other Publisher' sample.exe } 'Unexpected publisher*'
    $sig.TimeStamperCertificate = $null
    Assert-Rejected { Assert-Publisher $sig 'Example Publisher' sample.exe } 'Missing or invalid*'
    $sig.Status = 'NotSigned'
    $sig.SignerCertificate = $null
    Assert-Rejected { Assert-Publisher $sig 'Example Publisher' sample.msi } 'Missing or invalid*'

    $payload = New-Item -ItemType Directory -Path (Join-Path $dir.FullName 'PFiles/HoloDisc')
    Assert-Rejected { $null = Get-InstalledPrograms $payload.FullName } 'Expected one holodisc-desktop.exe*'
    $null = New-Item -ItemType File -Path (Join-Path $payload.FullName 'holodisc-desktop.exe')
    Assert-Rejected { $null = Get-InstalledPrograms $payload.FullName } 'Expected one holodisc-mcp.exe*'
    $null = New-Item -ItemType File -Path (Join-Path $payload.FullName 'holodisc-mcp.exe')
    $programs = @(Get-InstalledPrograms $dir.FullName)
    if ($programs.Count -ne 2) { throw 'Both installed programs must be checked.' }
    $null = New-Item -ItemType File -Path (Join-Path $dir.FullName 'holodisc-mcp.exe')
    Assert-Rejected { $null = Get-InstalledPrograms $dir.FullName } 'Expected one holodisc-mcp.exe*found 2*'

    # Use different fake payloads to catch checks against a stale copy or the
    # unsigned build output. Both package formats must fail on a bad inner file.
    & {
        $previousTemp = $env:RUNNER_TEMP
        $env:RUNNER_TEMP = $dir.FullName
        $checked = [Collections.Generic.List[string]]::new()
        function Expand-Installer($Installer, $Directory) {
            $nested = New-Item -ItemType Directory -Path (Join-Path $Directory 'payload')
            foreach ($program in $programs) {
                Set-Content -LiteralPath (Join-Path $nested.FullName $program.Name) -Value $Installer.Name
            }
        }
        function Test-ReleaseFile($File, $SignTool) {
            if ($File.Name -in 'holodisc-desktop.exe','holodisc-mcp.exe') {
                if ((Get-Content -LiteralPath $File.FullName -Raw).Trim() -ne $package.Name) {
                    throw 'Checked the wrong installer payload.'
                }
                if ($File.Name -eq $bad) { throw "Rejected $bad" }
            }
            $checked.Add($File.Name)
        }
        try {
            foreach ($name in 'HoloDisc.msi','HoloDisc-setup.exe') {
                $package = New-Item -ItemType File -Path (Join-Path $dir.FullName $name)
                $checked.Clear()
                $bad = ''
                Test-Installer $package 'test'
                if (($checked -join ',') -ne "$name,holodisc-desktop.exe,holodisc-mcp.exe") {
                    throw "Incomplete checks on $name."
                }
                foreach ($bad in 'holodisc-desktop.exe','holodisc-mcp.exe') {
                    Assert-Rejected { Test-Installer $package 'test' } "Rejected $bad"
                }
            }
            if (@(Get-ChildItem -LiteralPath $dir.FullName -Directory).Count -ne 1) {
                throw 'Temporary installer files were left behind.'
            }
        } finally {
            $env:RUNNER_TEMP = $previousTemp
        }
    }
} finally {
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}
Write-Host 'Signing configuration and signature rejection tests passed.'
