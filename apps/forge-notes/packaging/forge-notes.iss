; Forge Notes for Windows: Inno Setup script, built by
; .github/workflows/forge-notes.yml (iscc /DAppVersion=x.y.z /DSource=<dir> ...).
; A per-user install (no admin prompt). Uninstalling keeps your notes
; (Documents\Forge Notes) and the downloaded speech model.
#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef Source
  #define Source "..\build\windows\x64\runner\Release"
#endif

[Setup]
AppId={{6B0E7C1E-3F0B-4C51-9A7E-F04E5E0A11CE}
AppName=Forge Notes
AppVersion={#AppVersion}
AppPublisher=Forge OS
DefaultDirName={localappdata}\Programs\Forge Notes
DefaultGroupName=Forge Notes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputBaseFilename=ForgeNotesSetup-{#AppVersion}-x64
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\forge-notes.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
; The app holds this while it runs (windows/runner/main.cpp).
AppMutex=ForgeNotesSingleInstance

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Forge Notes"; Filename: "{app}\forge-notes.exe"
Name: "{autodesktop}\Forge Notes"; Filename: "{app}\forge-notes.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\forge-notes.exe"; Description: "{cm:LaunchProgram,Forge Notes}"; Flags: nowait postinstall skipifsilent
