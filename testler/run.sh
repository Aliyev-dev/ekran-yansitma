#!/bin/bash
# Mac və planşet kodunun bir-birini başa düşdüyünü yoxlayır. Planşet lazım deyil.
set -eo pipefail
cd "$(dirname "$0")"
J="/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin"
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
A=../android/java/az/ekran/yansitma
"$J/javac" -d "$OUT" "$A/Link.java" "$A/Net.java" TabletSide.java & JAVAC=$!
xcrun swiftc -Onone -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 ../mac/Link.swift MacSide.swift -o "$OUT/mac" & SWIFTC=$!
wait $JAVAC; wait $SWIFTC
"$OUT/mac" "$J/java" "$OUT"
