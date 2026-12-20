#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
[Setup]
AppId={{7D2E9A41-3B8C-4F65-A1D0-92C6E5B73F08}
AppName=Gitdrop
AppVersion={#AppVersion}
AppPublisher=Gitdrop
DefaultDirName={autopf}\Gitdrop
DefaultGroupName=Gitdrop
DisableProgramGroupPage=yes
OutputDir=Output
OutputBaseFilename=Gitdrop-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
UninstallDisplayIcon={app}\gitdrop.exe

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Gitdrop"; Filename: "{app}\gitdrop.exe"
Name: "{autodesktop}\Gitdrop"; Filename: "{app}\gitdrop.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\gitdrop.exe"; Description: "Launch Gitdrop"; Flags: nowait postinstall skipifsilent
