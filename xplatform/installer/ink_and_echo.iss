; Inno Setup script for the Echoleaf Windows desktop build.
; Paths are relative to this file (xplatform\installer\).
; Drive the version from the command line:
;   ISCC /DAppVersion=1.0.0 ink_and_echo.iss

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#define MyAppName "Echoleaf"
; Legacy name kept so DefaultDirName preserves the on-disk default path and
; [InstallDelete] cleans up pre-rename shortcuts (AppId already reuses any
; existing install dir on upgrade).
#define MyAppLegacyName "Ink and Echo"
#define MyAppPublisher "Rexhep Rexhepi"
#define MyAppURL "https://github.com/rRexhepi/InkAndEcho"
#define MyAppExeName "ink_and_echo.exe"

[Setup]
AppId={{5D0260C1-EFFC-4E5C-948D-4518EE4BA7FA}
AppName={#MyAppName}
AppVersion={#AppVersion}
AppVerName={#MyAppName} {#AppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}
DefaultDirName={autopf}\{#MyAppLegacyName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\dist
OutputBaseFilename=echoleaf-{#AppVersion}-windows-x64
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[InstallDelete]
Type: files; Name: "{autoprograms}\{#MyAppLegacyName}.lnk"
Type: files; Name: "{autodesktop}\{#MyAppLegacyName}.lnk"

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
