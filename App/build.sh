#!/bin/zsh
# Builds App/build/Groundline.app. Set SIGN_IDENTITY to sign with a certificate.
set -euo pipefail
cd ${0:A:h}/..
swift build -c release --product GroundlineApp
swift build -c release --product groundline
app=App/build/Groundline.app icons=$(mktemp -d)/AppIcon.iconset
rm -rf $app; mkdir -p $app/Contents/{MacOS,Helpers,Resources} $icons
cp $(swift build -c release --show-bin-path)/GroundlineApp $app/Contents/MacOS/Groundline
cp $(swift build -c release --show-bin-path)/groundline $app/Contents/Helpers/
cp App/Info.plist $app/Contents/
cp Sources/LazPerf/LICENSE $app/Contents/Resources/LazPerf-LICENSE.txt
cp App/Garden.jpg App/Credits.html App/Agent/agent.so Link/GroundlineLink.apk $app/Contents/Resources/
for size in 16 32 128 256 512; do
    sips -z $size $size App/AppIcon.png --out $icons/icon_${size}x$size.png >/dev/null
    sips -z $((size * 2)) $((size * 2)) App/AppIcon.png --out $icons/icon_${size}x$size@2x.png >/dev/null
done
iconutil -c icns $icons -o $app/Contents/Resources/AppIcon.icns
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" $app/Contents/Helpers/groundline
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" $app
echo "Built $app"
