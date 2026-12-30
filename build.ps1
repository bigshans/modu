# Windows 构建脚本：flutter build windows --release，并把产物打包到 dist\
#
# 用法（在仓库根目录的 PowerShell 里跑）：
#   .\build.ps1
#   .\build.ps1 -Suffix dev       # 产物名带 -dev，形如 modu-1.1.4-dev-windows-x64.zip
#
# 需要：
#   - Flutter SDK（Windows 版）
#   - Visual Studio 2022，安装「使用 C++ 的桌面开发」工作负载
param(
  [string]$Suffix = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

# ---------------------------------------------------------------- 版本号
$versionLine = Select-String -Path "pubspec.yaml" -Pattern '^version:\s*(.+)$' |
  Select-Object -First 1
if (-not $versionLine) { throw "读不到 pubspec.yaml 里的 version" }
$rawVersion = $versionLine.Matches[0].Groups[1].Value.Trim()
$version = ($rawVersion -split '\+')[0]
$nameVer = if ($Suffix) { "$version-$Suffix" } else { $version }

Write-Host "==> modu $nameVer (Windows x64)" -ForegroundColor Cyan

# ---------------------------------------------------------------- 构建
flutter pub get
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

flutter build windows --release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$releaseDir = "build\windows\x64\runner\Release"
if (-not (Test-Path $releaseDir)) { throw "没找到构建产物目录 $releaseDir" }

# ---------------------------------------------------------------- 打包
$dist = Join-Path $root "dist"
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$zip = Join-Path $dist "modu-$nameVer-windows-x64.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $releaseDir "*") -DestinationPath $zip

Write-Host "构建完成：$zip" -ForegroundColor Green

# ---------------------------------------------------------------- 安装包（可选）
# 装了 Inno Setup 的话顺手打一个带卸载项的安装包
$iscc = @(
  "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
  "C:\Program Files\Inno Setup 6\ISCC.exe",
  "C:\Program Files (x86)\Inno Setup 7\ISCC.exe",
  "C:\Program Files\Inno Setup 7\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($iscc) {
  Write-Host "==> 打 Windows 安装包（Inno Setup）" -ForegroundColor Cyan
  & $iscc "/DAppVersion=$version" "/DOutputVersion=$nameVer" "packaging\windows\modu.iss"
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Get-ChildItem $dist | Sort-Object LastWriteTime -Descending |
  Select-Object -First 5 | ForEach-Object { "    $($_.Name)" }
