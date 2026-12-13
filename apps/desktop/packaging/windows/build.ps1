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

function Get-InstalledPrograms([string]$Directory) {
    foreach ($name in 'holodisc-desktop.exe','holodisc-mcp.exe') {
        $found = @(Get-ChildItem -LiteralPath $Directory -Recurse -File -Force -Filter $name)
        if ($found.Count -ne 1) { throw "Expected one $name in the extracted installer, found $($found.Count)." }
        $found[0]
    }
}

function Expand-Installer([IO.FileInfo]$Installer, [string]$Directory) {
    if ($Installer.Extension -eq '.msi') {
        # An administrative image expands the MSI without installing HoloDisc on the runner.
        $arguments = '/a "{0}" /qn /norestart TARGETDIR="{1}"' -f $Installer.FullName, $Directory
        $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $arguments -Wait -PassThru
        if ($process.ExitCode -ne 0) { throw "MSI extraction failed ($($process.ExitCode))." }
    } elseif ($Installer.Extension -eq '.exe') {
        & "$env:ProgramFiles\7-Zip\7z.exe" x -y "-o$Directory" $Installer.FullName | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "NSIS extraction failed ($LASTEXITCODE)." }
    } else {
        throw "Unexpected installer type: $($Installer.Extension)"
    }
}

function Test-ReleaseFile([IO.FileInfo]$File, [string]$SignTool) {
    if (!$UnsignedTest) {
        Assert-Publisher (Get-AuthenticodeSignature -LiteralPath $File.FullName) $env:WINDOWS_SIGNING_PUBLISHER $File.Name
        & $SignTool verify /pa /all /tw $File.FullName | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "SignTool verification failed for $($File.Name)" }
    }
    $digest = (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash
    Write-Host "SHA256 $digest  $($File.Name)"
}

function Test-Installer([IO.FileInfo]$Installer, [string]$SignTool) {
    Test-ReleaseFile $Installer $SignTool
    # Tauri patches and signs the app separately for MSI and NSIS, then restores
    # the unsigned build output. Verify the bytes shipped in each installer.
    $dir = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ([guid]::NewGuid().ToString()))
    try {
        Expand-Installer $Installer $dir.FullName
        foreach ($program in (Get-InstalledPrograms $dir.FullName)) {
            Test-ReleaseFile $program $SignTool
        }
    } finally {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force
    }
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
    $signTool = ''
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
        $signTool = $tool.FullName
        $options += @('--config', (New-SigningConfig $dir.FullName $signTool $library.FullName))
    }
    & npx @options
    if ($LASTEXITCODE -ne 0) { throw "Tauri build failed ($LASTEXITCODE)" }

    $release = 'src-tauri/target/release'
    foreach ($pattern in 'msi/*.msi','nsis/*.exe') {
        $items = @(Get-ChildItem "$release/bundle/$pattern" -File)
        if ($items.Count -ne 1) { throw "Expected one installer matching $pattern" }
        Test-Installer $items[0] $signTool
    }
}

if ($MyInvocation.InvocationName -ne '.') { Build-Installers }
