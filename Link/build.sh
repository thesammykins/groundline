#!/bin/bash
# Builds Link/build/GroundlineLink.apk for the RC 2. Needs a JDK, and in ANDROID_HOME Android's build-tools and platforms/android-30.
# Android only updates an app signed with the same key, so keep the one this makes in KEY the first time.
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
javac --release 11 -classpath "$platform" -d build/classes $(find src -name '*.java')
"$tools"d8 --release --min-api 30 --lib "$platform" --output build $(find build/classes -name '*.class')
"$tools"aapt2 link -o build/bare.apk -I "$platform" --manifest AndroidManifest.xml
(cd build && "$tools"aapt add bare.apk classes.dex >/dev/null)
"$tools"zipalign -f 4 build/bare.apk build/aligned.apk
"$tools"apksigner sign --ks "$KEY" --ks-pass file:"$PASS" --out build/GroundlineLink.apk build/aligned.apk
"$tools"apksigner verify build/GroundlineLink.apk
ls -l build/GroundlineLink.apk
