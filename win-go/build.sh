#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x ../.tools/go/bin/go ]]; then export PATH="$PWD/../.tools/go/bin:$PATH"; fi
export GOCACHE="${GOCACHE:-${TMPDIR:-/tmp}/DeskBridge-GoCache}"
export GOOS=windows GOARCH=amd64 CGO_ENABLED=0
mkdir -p ../win/dist installer/payload
python3 make_syso.py ../win/AppIcon.ico rsrc_windows_amd64.syso
cp rsrc_windows_amd64.syso installer/
go build -trimpath -ldflags="-s -w -H=windowsgui" -o ../win/dist/DeskBridgeWin-1.6.3.exe .
cp ../win/dist/DeskBridgeWin-1.6.3.exe ../win/dist/DeskBridgeWin.exe
cp ../win/dist/DeskBridgeWin.exe installer/payload/
(cd installer && go build -trimpath -ldflags="-s -w -H=windowsgui" -o ../../win/dist/DeskBridgeWin-Setup-1.6.3.exe .)
