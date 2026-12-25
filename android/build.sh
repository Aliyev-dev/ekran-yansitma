#!/bin/bash
# Planşet tətbiqini yığır: dist/EkranYansitma.apk (Android Studio və SDK 36 lazımdır)
set -eo pipefail
cd "$(dirname "$0")"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"; T="$SDK/build-tools/36.0.0"; J="$SDK/platforms/android-36/android.jar"
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"; export PATH="$JAVA_HOME/bin:$PATH"
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
mkdir -p ../dist "$OUT/classes"
"$T/aapt2" compile --dir res -o "$OUT/res.zip"
"$T/aapt2" link -I "$J" --manifest AndroidManifest.xml --java "$OUT/gen" -o "$OUT/a.apk" "$OUT/res.zip"
javac -nowarn -Xlint:-options -source 17 -target 17 -classpath "$J" -d "$OUT/classes" java/az/ekran/yansitma/*.java "$OUT"/gen/az/ekran/yansitma/R.java
find "$OUT/classes" -name '*.class' -print0 | xargs -0 "$T/d8" --release --min-api 26 --lib "$J" --output "$OUT"
(cd "$OUT" && zip -qj a.apk classes.dex)
"$T/zipalign" -f 4 "$OUT/a.apk" "$OUT/b.apk"
# Öz inkişaf açarın. Git-ə qoyma: yeniləmələr eyni açarla imzalanmalıdır.
[ -f dev.keystore ] || keytool -genkeypair -keystore dev.keystore -storepass android -alias dev -keyalg RSA -keysize 3072 -validity 10000 -dname CN=EkranYansitma 2>/dev/null
"$T/apksigner" sign --ks dev.keystore --ks-pass pass:android --out ../dist/EkranYansitma.apk "$OUT/b.apk"
rm -f ../dist/EkranYansitma.apk.idsig
echo "Hazırdır: dist/EkranYansitma.apk"
