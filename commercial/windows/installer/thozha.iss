; Inno Setup 6 script for Thozha Beta 2 (Windows 11 x64). Per-user install: no elevation required.
#ifndef SourceDir
  #define SourceDir "..\dist\app"
#endif
#ifndef OutDir
  #define OutDir "..\dist"
#endif

[Setup]
AppId={{6F1B2E57-3C7A-4B8E-9D21-7A0F5C3E8B14}
AppName=Thozha
AppVersion=0.2.0-beta2
AppPublisher=Thozha
DefaultDirName={autopf}\Thozha
DefaultGroupName=Thozha
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.22000
OutputDir={#OutDir}
OutputBaseFilename=Thozha-Beta2-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName=Thozha
UninstallDisplayIcon={app}\Thozha.exe
CloseApplications=yes
RestartApplications=no
LicenseFile={#SourceDir}\THIRD_PARTY_COMPONENTS.md
; Signing: configure a SignTool entry in the Inno IDE (or pass /S) with your own certificate.
; SignTool=thozhasign
; SignedUninstaller=yes

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
Name: "startup"; Description: "Start Thozha when I sign in"; Flags: unchecked

[Files]
Source: "{#SourceDir}\Thozha.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\thozha_core.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\THIRD_PARTY_COMPONENTS.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\licenses\*"; DestDir: "{app}\licenses"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\Thozha"; Filename: "{app}\Thozha.exe"
Name: "{group}\Uninstall Thozha"; Filename: "{uninstallexe}"
Name: "{autodesktop}"; Filename: "{app}\Thozha.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Thozha"; ValueData: """{app}\Thozha.exe"" --background"; Tasks: startup; Flags: uninsdeletevalue

[Run]
Filename: "{app}\Thozha.exe"; Description: "Launch Thozha"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{cmd}"; Parameters: "/C taskkill /IM Thozha.exe /F"; Flags: runhidden; RunOnceId: "KillThozha"

[UninstallDelete]
; User data (%APPDATA%\Thozha: settings, memory, tasks, DPAPI secrets) is kept unless the user removes it.
Type: filesandordirs; Name: "{app}"

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
  if not IsWin64 then begin MsgBox('Thozha requires 64-bit Windows 11.', mbError, MB_OK); Result := False; end;
end;
