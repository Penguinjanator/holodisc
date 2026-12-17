# Exercise the packaged UI conditions without installing or running custom DLLs.
param([Parameter(Mandatory)][string]$Msi)
$ErrorActionPreference = 'Stop'
$installer = New-Object -ComObject WindowsInstaller.Installer
$database = $installer.OpenDatabase($Msi, 0)
$session = $installer.OpenPackage($Msi, 1)
if ($session.Property('WIXUI_DONTVALIDATEPATH')) { throw 'Folder validation disabled' }
if ($session.DoAction('CostInitialize') -ne 1) { throw "MSI action failed: 'CostInitialize'" }
if ($session.DoAction('FileCost') -ne 1) { throw "MSI action failed: 'FileCost'" }
if ($session.DoAction('CostFinalize') -ne 1) { throw "MSI action failed: 'CostFinalize'" }
if ($session.DoAction('SetHoloDiscDefaultDir') -ne 1) { throw "MSI action failed: 'SetHoloDiscDefaultDir'" }
$default = $session.Property('HoloDiscDefaultDir')
if (!$default -or $default -ne $session.Property('INSTALLDIR')) { throw 'Unexpected fresh MSI destination' }

function Test-Folder($dialog, $button, $path, $expected, $result = $null) {
    $session.Property('INSTALLDIR') = $path
    # Simulate returning to the picker after a successful validation.
    $session.Property('WIXUI_INSTALLDIR_VALID') = '1'
    $view = $database.OpenView("SELECT ``Event``, ``Argument``, ``Condition`` FROM ``ControlEvent`` WHERE ``Dialog_``='$dialog' AND ``Control_``='$button' ORDER BY ``Ordering``")
    $view.Execute()
    $checked = $false
    $rejected = $false
    while ($row = $view.Fetch()) {
        $condition = $session.EvaluateCondition($row.StringData(3))
        if ($condition -eq 3) { throw 'Invalid MSI condition' }
        if ($condition -eq 0) { continue }
        $argument = $row.StringData(2)
        if ($row.StringData(1) -eq '[WIXUI_INSTALLDIR_VALID]') {
            $session.Property('WIXUI_INSTALLDIR_VALID') = $argument
        } elseif ($argument -eq 'WixUIValidatePath') {
            $checked = $true
            if ($null -ne $result) { $session.Property('WIXUI_INSTALLDIR_VALID') = $result }
        } elseif ($argument -eq 'InvalidDirDlg') {
            $rejected = $true
        }
    }
    $view.Close()
    if (!$checked -or $rejected -eq $expected) { throw "Unexpected folder decision for $dialog at $path" }
}

# A missing DLL result may only admit the exact default. A returned result wins.
Test-Folder InstallDirDlg Next $default $true
Test-Folder InstallDirDlg Next $default $false '0'
Test-Folder InstallDirDlg Next 'D:\HoloDisc\' $true '1'
Test-Folder InstallDirDlg Next ($default + 'subfolder\') $false
Test-Folder InstallDirDlg Next '\\server\share\' $false
Test-Folder BrowseDlg OK '\\server\share\' $false
