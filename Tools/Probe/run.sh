#!/bin/sh
# Builds the probe as an ad-hoc signed .app bundle and runs it.
# A bare CLI binary is denied RFCOMM access by macOS Bluetooth privacy (TCC);
# launching it as an app bundle via `open` makes it its own responsible process.
#
# Usage: Tools/Probe/run.sh [address] [rfcomm-channel]
# Without an address the probe picks the paired Huawei earbuds itself.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${PROBE_OUT:-$HERE/../../build/probe}"
APP="$OUT/BudsProbe.app"
LOG="$OUT/probe.log"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -framework IOBluetooth "$HERE/main.swift" -o "$APP/Contents/MacOS/BudsProbe"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
: > "$LOG"
open -W -n "$APP" --stdout "$LOG" --stderr "$LOG" --args "$@"
cat "$LOG"
