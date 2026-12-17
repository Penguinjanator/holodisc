# Run only on a fresh, disposable GitHub-hosted Windows runner.
$ErrorActionPreference = 'Stop'
if ($env:HOLODISC_RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Expected a disposable runner' }
Set-Location "$PSScriptRoot/../../src-tauri/target/release/bundle"
$msi = (Get-Item msi/*.msi).FullName
$exe = (Get-Item nsis/*.exe).FullName
pwsh -NoProfile -File "$PSScriptRoot/test-folder.ps1" -Msi $msi
if ($LASTEXITCODE) { throw "MSI folder checks failed" }
$result = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
if ($result.ExitCode -ne 0) { throw "MSI installation failed: $($result.ExitCode)" }
$app = "$env:ProgramFiles\HoloDisc\holodisc-desktop.exe"
$hash = (Get-FileHash $app).Hash
foreach ($mode in '/P', '/S') {
  $result = Start-Process $exe -ArgumentList $mode -PassThru
  if (!$result.WaitForExit(60000)) { throw "EXE $mode did not stop at the MSI check" }
  if ($result.ExitCode -ne 1638) { throw "EXE $mode returned $($result.ExitCode) instead of 1638" }
  if ((Get-FileHash $app).Hash -ne $hash) { throw "EXE $mode changed the MSI installation" }
  if (Test-Path "$env:LOCALAPPDATA\HoloDisc\holodisc-desktop.exe") { throw 'Duplicate installation' }
}
