; Ally Sleep Fix installer (NSIS 3)
Unicode true
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!include "x64.nsh"
!include "LogicLib.nsh"
!include "nsDialogs.nsh"
!include "Sections.nsh"

!define APPNAME   "Ally Sleep Fix"
!define APPKEY    "AllySleepFix"
!define VERSION   "1.0.0"
!define PUBLISHER "thecreativeone91"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APPKEY}"
!define PS        '"$WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass'

Name "${APPNAME}"
OutFile "..\build\AllySleepFix-Setup-${VERSION}.exe"
InstallDir "$PROGRAMFILES64\${APPKEY}"
RequestExecutionLevel admin
ShowInstDetails show
ShowUninstDetails show
BrandingText "${APPNAME} ${VERSION}"

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${APPNAME}"
VIAddVersionKey "FileDescription" "${APPNAME} Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "CompanyName" "${PUBLISHER}"
VIAddVersionKey "LegalCopyright" "MIT License"

!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "${APPNAME} ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "Fixes sleep on the ROG Xbox Ally X and other Windows handhelds:$\r$\n$\r$\n\
  - games resume properly after wake$\r$\n\
  - no more random wake-ups$\r$\n\
  - far less battery drain while asleep$\r$\n$\r$\n\
Your current settings are backed up first, and uninstalling puts them all back.$\r$\n$\r$\n\
Close any running game before continuing."
!define MUI_COMPONENTSPAGE_SMALLDESC
!define MUI_FINISHPAGE_TEXT "${APPNAME} is installed and active.$\r$\n$\r$\nThe fixes are re-applied at every boot. Uninstall from Settings > Apps to restore your original settings."
!define MUI_FINISHPAGE_SHOWREADME "$INSTDIR\README.txt"
!define MUI_FINISHPAGE_SHOWREADME_TEXT "Show what was changed"
!define MUI_FINISHPAGE_SHOWREADME_NOTCHECKED

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
Page custom OptionsPage OptionsPageLeave
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

Var Dlg
Var HibCombo
Var NetCheck
Var LockCheck
Var HibMinutes
Var KeepNet
Var KeepLock

; ------------------------------------------------------------------ sections
Section "Sleep and wake fixes (required)" SecCore
  SectionIn RO
  ${DisableX64FSRedirection}
  SetRegView 64
  SetOutPath "$INSTDIR"
  File "common.ps1"
  File "apply.ps1"
  File "restore.ps1"
  File "README.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  WriteRegStr   HKLM "${UNINSTKEY}" "DisplayName" "${APPNAME}"
  WriteRegStr   HKLM "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr   HKLM "${UNINSTKEY}" "Publisher" "${PUBLISHER}"
  WriteRegStr   HKLM "${UNINSTKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr   HKLM "${UNINSTKEY}" "DisplayIcon" "$INSTDIR\Uninstall.exe"
  WriteRegStr   HKLM "${UNINSTKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr   HKLM "${UNINSTKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoRepair" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "EstimatedSize" 100
SectionEnd

Section "Game suspend/resume helper (recommended)" SecHelper
  ${DisableX64FSRedirection}
  SetOutPath "$INSTDIR"
  ; Stop a running copy so the file can be replaced (it unfreezes anything first).
  ${If} ${FileExists} "$INSTDIR\AllySleepHelper.exe"
    nsExec::Exec '"$INSTDIR\AllySleepHelper.exe" --exit'
    Pop $0
    Sleep 1500
    nsExec::Exec 'taskkill /F /IM AllySleepHelper.exe'
    Pop $0
  ${EndIf}
  File "..\build\AllySleepHelper.exe"
SectionEnd

Section "-Apply"
  ${DisableX64FSRedirection}
  StrCpy $0 "-HibernateAfterMinutes $HibMinutes"
  ${If} $KeepNet == 1
    StrCpy $0 "$0 -KeepNetworkOnAC"
  ${EndIf}
  ${If} $KeepLock == 1
    StrCpy $0 "$0 -KeepWakePassword"
  ${EndIf}
  ${IfNot} ${SectionIsSelected} ${SecHelper}
    StrCpy $0 "$0 -NoHelper"
    Delete "$INSTDIR\AllySleepHelper.exe"
  ${EndIf}
  DetailPrint "Backing up current settings and applying fixes..."
  nsExec::ExecToLog '${PS} -File "$INSTDIR\apply.ps1" $0'
  Pop $1
  ${If} $1 != 0
    MessageBox MB_ICONEXCLAMATION|MB_OK "Some settings could not be applied (code $1).$\r$\nSee C:\ProgramData\AllySleepFix\install.log"
  ${EndIf}
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecCore} "Disconnected standby, no wake timers, no update/maintenance wake-ups, no network wake, hibernate after a long sleep on battery. Backed up and fully restored on uninstall."
  !insertmacro MUI_DESCRIPTION_TEXT ${SecHelper} "Tiny background program that freezes the running game when the device sleeps and unfreezes it after wake, so games resume cleanly. Never touches Playnite, AnyFSE, Xbox app, Armoury Crate or Steam."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; ------------------------------------------------------------------ options page
Function OptionsPage
  !insertmacro MUI_HEADER_TEXT "Sleep options" "The defaults are recommended for most people."
  nsDialogs::Create 1018
  Pop $Dlg
  ${If} $Dlg == error
    Abort
  ${EndIf}

  ${NSD_CreateLabel} 0 0 100% 20u "When asleep on battery for this long, switch to hibernate (uses no battery; the game still resumes):"
  Pop $0
  ${NSD_CreateDropList} 0 22u 60% 80u ""
  Pop $HibCombo
  ${NSD_CB_AddString} $HibCombo "1 hour"
  ${NSD_CB_AddString} $HibCombo "2 hours"
  ${NSD_CB_AddString} $HibCombo "3 hours (recommended)"
  ${NSD_CB_AddString} $HibCombo "6 hours"
  ${NSD_CB_AddString} $HibCombo "12 hours"
  ${NSD_CB_AddString} $HibCombo "Never"
  ${Select} $HibMinutes
    ${Case} 60
      ${NSD_CB_SelectString} $HibCombo "1 hour"
    ${Case} 120
      ${NSD_CB_SelectString} $HibCombo "2 hours"
    ${Case} 360
      ${NSD_CB_SelectString} $HibCombo "6 hours"
    ${Case} 720
      ${NSD_CB_SelectString} $HibCombo "12 hours"
    ${Case} 0
      ${NSD_CB_SelectString} $HibCombo "Never"
    ${CaseElse}
      ${NSD_CB_SelectString} $HibCombo "3 hours (recommended)"
  ${EndSelect}

  ${NSD_CreateCheckbox} 0 50u 100% 20u "Stay connected to the network while asleep when plugged in / docked$\r$\n(allows downloads while charging, but the device may wake more often)"
  Pop $NetCheck
  ${If} $KeepNet == 1
    ${NSD_Check} $NetCheck
  ${EndIf}

  ${NSD_CreateCheckbox} 0 78u 100% 20u "Keep asking for my PIN / password on wake$\r$\n(leave unticked to go straight back into the game)"
  Pop $LockCheck
  ${If} $KeepLock == 1
    ${NSD_Check} $LockCheck
  ${EndIf}

  ${NSD_CreateLabel} 0 108u 100% 30u "Tip: to switch off the stick RGB while asleep, use Armoury Crate SE > Settings > lights off in sleep mode."
  Pop $0

  nsDialogs::Show
FunctionEnd

Function OptionsPageLeave
  ${NSD_GetText} $HibCombo $0
  ${Select} $0
    ${Case} "1 hour"
      StrCpy $HibMinutes 60
    ${Case} "2 hours"
      StrCpy $HibMinutes 120
    ${Case} "6 hours"
      StrCpy $HibMinutes 360
    ${Case} "12 hours"
      StrCpy $HibMinutes 720
    ${Case} "Never"
      StrCpy $HibMinutes 0
    ${CaseElse}
      StrCpy $HibMinutes 180
  ${EndSelect}
  ${NSD_GetState} $NetCheck $KeepNet
  ${NSD_GetState} $LockCheck $KeepLock
FunctionEnd

; ------------------------------------------------------------------ init
Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "${APPNAME} requires 64-bit Windows."
    Abort
  ${EndIf}
  SetRegView 64
  StrCpy $HibMinutes 180
  StrCpy $KeepNet 0
  StrCpy $KeepLock 0
FunctionEnd

; ------------------------------------------------------------------ uninstall
Function un.onInit
  SetRegView 64
FunctionEnd

Section "Uninstall"
  ${DisableX64FSRedirection}
  SetRegView 64
  DetailPrint "Restoring your original settings..."
  ${If} ${FileExists} "$INSTDIR\restore.ps1"
    nsExec::ExecToLog '${PS} -File "$INSTDIR\restore.ps1"'
    Pop $0
  ${EndIf}
  nsExec::Exec 'taskkill /F /IM AllySleepHelper.exe'
  Pop $0

  Delete "$INSTDIR\AllySleepHelper.exe"
  Delete "$INSTDIR\common.ps1"
  Delete "$INSTDIR\apply.ps1"
  Delete "$INSTDIR\restore.ps1"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "${UNINSTKEY}"
SectionEnd
