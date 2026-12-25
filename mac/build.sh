#!/bin/sh
# Mac tətbiqini yığır: dist/Ekran Yansitma.app
set -e
cd "$(dirname "$0")"
APP="../dist/Ekran Yansitma.app/Contents"
mkdir -p "$APP/MacOS"
cp Info.plist "$APP/Info.plist"
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -import-objc-header VirtualDisplay.h Link.swift Streamer.swift TabletDisplay.swift Side.swift Windows.swift Panel.swift App.swift -o "$APP/MacOS/EkranYansitma"
# Sabit imza: ekran yazma icazəsi hər yığmadan sonra itməsin. Sertifikat yoxdursa, müvəqqəti imza.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${ID:--}" "../dist/Ekran Yansitma.app"
echo "Hazırdır: dist/Ekran Yansitma.app"
