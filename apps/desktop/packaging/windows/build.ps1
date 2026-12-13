# Run from the desktop package directory on a clean Windows runner.
[CmdletBinding()]
param([switch]$UnsignedTest)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-Publisher($Signature, [string]$Expected, [string]$FileName) {
    if ($Signature.Status -ne 'Valid' -or !$Signature.SignerCertificate -or !$Signature.TimeStamperCertificate) {
        throw "Missing or invalid timestamped Authenticode signature on $FileName ($($Signature.Status))"
    }
    $name = $Signature.SignerCertificate.GetNameInfo('SimpleName', $false)
    if ($name -cne $Expected) { throw "Unexpected publisher on $FileName ($name)" }
}

function New-SigningConfig([string]$Directory, [string]$SignTool, [string]$Library) {
    $metadata = Join-Path $Directory 'metadata.json'
    @{
        Endpoint = $env:WINDOWS_SIGNING_ENDPOINT
        CodeSigningAccountName = $env:WINDOWS_SIGNING_ACCOUNT
        CertificateProfileName = $env:WINDOWS_SIGNING_PROFILE
    } | ConvertTo-Json | Set-Content -Encoding utf8NoBOM $metadata
    $config = Join-Path $Directory 'signing.json'
    # Tauri expands %1 for each app binary and installer, including the NSIS uninstaller.
    @{bundle = @{windows = @{signCommand = @{
        cmd = $SignTool
        args = @('sign','/fd','SHA256','/tr','http://timestamp.acs.microsoft.com',
                 '/td','SHA256','/dlib',$Library,'/dmdf',$metadata,'%1')
    }}}} | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM $config
    return $config
}

function Build-Installers {
    $options = @('tauri','build','--bundles','msi,nsis')
    if (!$UnsignedTest) {
        foreach ($key in 'WINDOWS_SIGNING_ENDPOINT','WINDOWS_SIGNING_ACCOUNT','WINDOWS_SIGNING_PROFILE','WINDOWS_SIGNING_PUBLISHER') {
            if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($key))) {
                throw "Missing $key. Refusing to produce unsigned release files."
            }
        }
        if ($env:WINDOWS_SIGNING_ENDPOINT -notmatch '^https://[a-z0-9-]+\.codesigning\.azure\.net/?$') {
            throw 'Invalid Microsoft Artifact Signing regional endpoint.'
        }
        $sdk = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin'
        $tool = Get-ChildItem "$sdk/10.*/x64/signtool.exe" |
            Sort-Object { [version]$_.Directory.Parent.Name } -Descending | Select-Object -First 1
        if (!$tool) { throw 'Windows SDK x64 SignTool is required.' }
        $dir = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ([guid]::NewGuid().ToString()))
        $archive = Join-Path $dir.FullName 'client.zip'
        Invoke-WebRequest 'https://api.nuget.org/v3-flatcontainer/microsoft.artifactsigning.client/1.0.151/microsoft.artifactsigning.client.1.0.151.nupkg' -OutFile $archive
        if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne '35375a4bc4e1102da729fc3d8d9925f774c3baae6b8b7ff6398d948ca9ab0d8a') {
            throw 'Artifact Signing client checksum mismatch.'
        }
        Expand-Archive $archive -DestinationPath $dir.FullName
        $library = Get-Item (Join-Path $dir.FullName 'bin/x64/Azure.CodeSigning.Dlib.dll')
        $options += @('--config', (New-SigningConfig $dir.FullName $tool.FullName $library.FullName))
    }
    & npx @options
    if ($LASTEXITCODE -ne 0) { throw "Tauri build failed ($LASTEXITCODE)" }

    $release = 'src-tauri/target/release'
    $files = @(
        Get-Item "$release/holodisc-desktop.exe"
        Get-Item "$release/holodisc-mcp.exe"
    )
    foreach ($pattern in 'msi/*.msi','nsis/*.exe') {
        $items = @(Get-ChildItem "$release/bundle/$pattern" -File)
        if ($items.Count -ne 1) { throw "Expected one installer matching $pattern" }
        $files += $items
    }
    foreach ($file in $files) {
        if (!$UnsignedTest) {
            Assert-Publisher (Get-AuthenticodeSignature -LiteralPath $file.FullName) $env:WINDOWS_SIGNING_PUBLISHER $file.Name
            & $tool.FullName verify /pa /all /tw $file.FullName
            if ($LASTEXITCODE -ne 0) { throw "SignTool verification failed for $($file.Name)" }
        }
        Get-FileHash $file.FullName -Algorithm SHA256
    }
}

if ($MyInvocation.InvocationName -ne '.') { Build-Installers }
