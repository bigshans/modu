; 墨读RSS Windows 安装包（Inno Setup 6 / 7）
;
; 编译（在仓库根目录）：
;   "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" packaging\windows\modu.iss
; 或者直接跑 build.ps1，它会在装了 Inno Setup 时自动打出安装包。
;
; 产物：dist\modu-<版本>-windows-x64-setup.exe
; 安装后：开始菜单 / 可选桌面快捷方式，控制面板「应用和功能」里有卸载项。

#ifndef AppVersion
  #define AppVersion "1.1.5"
#endif
#ifndef OutputVersion
  #define OutputVersion AppVersion
#endif

#define AppName "墨读RSS"
#define AppExeName "modu.exe"
#define SourceDir "..\..\build\windows\x64\runner\Release"

[Setup]
AppId={{8F3A2C0E-6D4B-4B8E-9B7E-2C1D5A6F7E8A}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=aerian
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\dist
OutputBaseFilename=modu-{#OutputVersion}-windows-x64-setup
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
