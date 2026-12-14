; Tauri 2.13's PageLeaveReinstall unconditionally calls the MSI uninstaller
; even when the user selected "Do not uninstall". Keep MSI upgrades on MSI.
!define MUI_CUSTOMFUNCTION_GUIINIT HoloDiscCheckInstaller

; At this point Tauri has declared its WiX lookup and installer mode variables.
; The GUI callback runs before any maintenance page, including passive setup.
!macro NSIS_HOOK_PREFINISHPAGE
  Function HoloDiscCheckInstaller
    Call FindWixInstall
    ${If} $WixSearchResult != ""
      ${IfNot} ${Silent}
      ${AndIf} $PassiveMode != 1
        MessageBox MB_OK|MB_ICONINFORMATION "Use the HoloDisc MSI to update your existing installation. This setup will close without making changes."
      ${EndIf}
      SetErrorLevel 1638
      Quit
    ${EndIf}
  FunctionEnd
!macroend

; Silent setup skips GUI callbacks. Recheck before writing the application.
!macro NSIS_HOOK_PREINSTALL
  Call HoloDiscCheckInstaller
!macroend
