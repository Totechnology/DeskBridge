; DeskBridge Win — Inno Setup Windows Installer Script
; Produces DeskBridgeWin-Setup-1.0.0.exe with icon, Start Menu, Desktop shortcut,
; optional auto-start on Windows boot, and Windows Firewall rules for 2.5G LAN.

[Setup]
AppId={{8D6B4A32-9C7F-4D81-A2B5-3E1F7C9E4A10}
AppName=DeskBridge Win
AppVersion=1.0.0
AppPublisher=DeskBridge
DefaultDirName={autopf}\DeskBridgeWin
DefaultGroupName=DeskBridge Win
SetupIconFile=AppIcon.ico
UninstallDisplayIcon={app}\DeskBridgeWin.exe
OutputDir=dist
OutputBaseFilename=DeskBridgeWin-Setup-1.0.0
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加选项:"
Name: "autostart"; Description: "开机自动启动 DeskBridge Win（推荐，支持关机自动回切 Mac）"; GroupDescription: "附加选项:"

[Files]
Source: "dist\DeskBridgeWin.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\DeskBridge Win"; Filename: "{app}\DeskBridgeWin.exe"
Name: "{autodesktop}\DeskBridge Win"; Filename: "{app}\DeskBridgeWin.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "DeskBridgeWin"; ValueData: """{app}\DeskBridgeWin.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""DeskBridge 2.5G LAN TCP"" dir=in action=allow protocol=TCP localport=47890-47891 profile=private"; Flags: runhidden
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""DeskBridge 2.5G LAN UDP"" dir=in action=allow protocol=UDP localport=47892 profile=private"; Flags: runhidden
Filename: "{app}\DeskBridgeWin.exe"; Description: "立即启动 DeskBridge Win"; Flags: nowait postinstall skipifsilent
