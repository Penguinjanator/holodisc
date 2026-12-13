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
} finally {
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}
Write-Host 'Signing configuration and signature rejection tests passed.'
