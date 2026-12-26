#!/bin/zsh
# Builds build/Mica.app. `./build.sh install` also copies it to /Applications.
set -e
cd "$(dirname "$0")"
source ./env.sh
A=build/Mica.app/Contents
rm -rf build/Mica.app && mkdir -p $A/MacOS $A/Resources build/icon

# The icon does not depend on the code, and is compiled again only when it changes.
icon() {
  [[ build/icon/Assets.car -nt app/Mica.icon/icon.json ]] && return
  xcrun actool app/Mica.icon --compile build/icon --app-icon Mica --platform macosx --minimum-deployment-target 26.0 \
    --output-partial-info-plist build/icon.plist >/dev/null
}
icon & ICON=$!
(cd core && cargo build --release --quiet)
swiftc -O -wmo -num-threads 4 -swift-version 5 -target arm64-apple-macosx26.0 -import-objc-header app/mica.h \
  app/Sources/*.swift core/target/release/libmica_core.a -Xlinker -dead_strip -o $A/MacOS/Mica
wait $ICON
strip -x $A/MacOS/Mica
cp core/target/release/mica-mcp $A/MacOS/
sed "s/app\.mica\.notes/$MICA_ID/" app/Info.plist > $A/Info.plist
cp -R app/Resources/. $A/Resources/
cp build/icon/Assets.car build/icon/Mica.icns $A/Resources/
# A certificate is optional. A stable one keeps folder permissions between builds; without it macOS asks again after each build.
ID=${MICA_SIGN:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
codesign --force --options runtime -i $MICA_ID -s "${ID:--}" $A/MacOS/mica-mcp
codesign --force --options runtime --entitlements app/Mica.entitlements -s "${ID:--}" build/Mica.app
echo "build/Mica.app  $(du -sh build/Mica.app | cut -f1)"
if [[ $1 == install ]]; then
  rm -rf /Applications/Mica.app && cp -R build/Mica.app /Applications/
  echo "Installed in /Applications"
fi
