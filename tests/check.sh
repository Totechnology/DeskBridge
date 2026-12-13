#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -x .tools/go/bin/go ]]; then export PATH="$PWD/.tools/go/bin:$PATH"; fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export LOCALAPPDATA="$work"
export DESKBRIDGE_WIRE_FIXTURE="$work/frames.bin"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$work/modules}"
export GOCACHE="${GOCACHE:-${TMPDIR:-/tmp}/DeskBridge-GoCache}"
export DESKBRIDGE_OFFER_FIXTURE="$work/offer.bin"
swiftc -swift-version 6 mac/Sources/DeskBridge/Models.swift tests/FileOfferFixture.swift -o "$work/offer"
"$work/offer" "$DESKBRIDGE_OFFER_FIXTURE"
(cd win-go && go test -count=1 -race -v ./... && GOOS=windows GOARCH=amd64 go vet -unsafeptr=false ./...)
swiftc -swift-version 6 -D HEADLESS_TEST mac/Sources/DeskBridge/{Models,MouseInventory,StateCoordinator,DDCController,DisplayLayoutManager,NetworkBridge,InputController,LaunchAgentManager,ClipboardManager,LidMonitor}.swift tests/CoreChecks.swift -o "$work/checks"
DESKBRIDGE_TEST_MODE=1 "$work/checks"
