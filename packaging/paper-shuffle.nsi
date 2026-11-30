Unicode true
!include "MUI2.nsh"

!ifndef APP_VERSION
  !define APP_VERSION "0.1.0"
!endif
!ifndef APP_DIR
  !define APP_DIR "..\client\build\windows\x64\runner\Release"
!endif
!ifndef OUTPUT_FILE
  !define OUTPUT_FILE "..\dist\PaperShuffle-${APP_VERSION}-Windows-x64.exe"
!endif

Name "Paper Shuffle"
OutFile "${OUTPUT_FILE}"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Paper Shuffle"
InstallDirRegKey HKCU "Software\Paper Shuffle" "InstallDir"
SetCompressor /SOLID lzma

!define MUI_ABORTWARNING
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Section
  SetOutPath "$INSTDIR"
  File /r "${APP_DIR}\*"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateDirectory "$SMPROGRAMS\Paper Shuffle"
  CreateShortCut "$SMPROGRAMS\Paper Shuffle\Paper Shuffle.lnk" "$INSTDIR\paper_shuffle.exe"
  WriteRegStr HKCU "Software\Paper Shuffle" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PaperShuffle" "DisplayName" "Paper Shuffle"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PaperShuffle" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PaperShuffle" "UninstallString" "$\"$INSTDIR\uninstall.exe$\""
SectionEnd

Section "Uninstall"
  Delete "$SMPROGRAMS\Paper Shuffle\Paper Shuffle.lnk"
  RMDir "$SMPROGRAMS\Paper Shuffle"
  Delete "$INSTDIR\*.dll"
  Delete "$INSTDIR\paper_shuffle.exe"
  Delete "$INSTDIR\uninstall.exe"
  RMDir /r "$INSTDIR\data"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "Software\Paper Shuffle"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PaperShuffle"
SectionEnd
