$ErrorActionPreference = "Stop"
Set-Location "$PSScriptRoot/../win-go"
$env:GOOS = "windows"
$env:GOARCH = "amd64"
$env:CGO_ENABLED = "0"
New-Item -ItemType Directory -Force -Path ../win/dist,installer/payload | Out-Null
python make_syso.py ../win/AppIcon.ico rsrc_windows_amd64.syso
if ($LASTEXITCODE -ne 0) {throw "Icon and version resources failed"}
Copy-Item rsrc_windows_amd64.syso installer/
go build -trimpath -ldflags="-s -w -H=windowsgui" -o ../win/dist/DeskBridgeWin-1.6.3.exe .
if ($LASTEXITCODE -ne 0) {throw "Windows build failed"}
Copy-Item ../win/dist/DeskBridgeWin-1.6.3.exe ../win/dist/DeskBridgeWin.exe
Copy-Item ../win/dist/DeskBridgeWin.exe installer/payload/
Set-Location installer
go build -trimpath -ldflags="-s -w -H=windowsgui" -o ../../win/dist/DeskBridgeWin-Setup-1.6.3.exe .
if ($LASTEXITCODE -ne 0) {throw "Installer build failed"}
