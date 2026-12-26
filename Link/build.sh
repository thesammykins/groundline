#!/bin/bash
# Builds Link/GroundlineLink.apk, which the Mac app carries. Needs a JDK, and in ANDROID_HOME Android's build-tools and platforms/android-30.
# Android only updates an app signed with the same key, so a build with your own can't update the one here. KEY says where yours is, and
# one is made there if there is none.
set -euo pipefail
cd "$(dirname "$0")"
KEY=${KEY:-$HOME/.groundline-link.p12} PASS=${KEY%.p12}.pass
tools=$(ls -d "$ANDROID_HOME"/build-tools/*/ | sort -V | tail -1) platform=$ANDROID_HOME/platforms/android-30/android.jar
if [ ! -f "$KEY" ]; then
    (umask 077; openssl rand -hex 24 > "$PASS")
    keytool -genkeypair -keystore "$KEY" -storetype PKCS12 -storepass:file "$PASS" -alias link -keyalg RSA -keysize 3072 -validity 10000 \
        -dname "CN=Groundline Link"
fi
rm -rf build; mkdir -p build/classes
"$tools"aapt2 compile --dir res -o build/res.zip
"$tools"aapt2 link -o build/bare.apk -I "$platform" --manifest AndroidManifest.xml --java build/gen build/res.zip
javac --release 11 -classpath "$platform" -d build/classes $(find src build/gen -name '*.java')
"$tools"d8 --release --min-api 30 --lib "$platform" --output build $(find build/classes -name '*.class')
(cd build && "$tools"aapt add bare.apk classes.dex >/dev/null)
"$tools"zipalign -f 4 build/bare.apk build/aligned.apk
"$tools"apksigner sign --v4-signing-enabled false --ks "$KEY" --ks-pass file:"$PASS" --out GroundlineLink.apk build/aligned.apk
"$tools"apksigner verify GroundlineLink.apk
ls -l GroundlineLink.apk
