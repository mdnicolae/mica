#!/bin/zsh
# Pictures of every screen, in build/shots. Uses a copy of the folder given as $1, or of the sample notes.
cd "$(dirname "$0")" && set -- "${1:-$PWD/app/Tests/Sample/Notes}" && rm -rf build/shots && mkdir -p build/shots/src build/Shots.app/Contents/MacOS
cp -R "$1" build/shots/Notes
sed -e 's/private(set) //; s/private //' -e 's/^app.run()$/onMain { CommandLine.arguments.count > 2 ? delegate.flows() : delegate.shots(CommandLine.arguments[1]) }\napp.run()/' app/Sources/main.swift > build/shots/src/main.swift
swiftc -Onone -num-threads 4 -swift-version 5 -target arm64-apple-macosx26.0 -import-objc-header app/mica.h \
  $(ls app/Sources/*.swift | grep -v main.swift) build/shots/src/main.swift app/Tests/shots.swift core/target/release/libmica_core.a -o build/Shots.app/Contents/MacOS/Shots || exit 1
rm -rf build/Shots.app/Contents/Resources && cp -R app/Resources build/Shots.app/Contents/Resources
cp build/icon/Assets.car build/icon/Mica.icns build/Shots.app/Contents/Resources/ 2>/dev/null # there after ./build.sh
sed 's/app.mica.notes/app.mica.notes.shots/; s/>Mica</>Shots</' app/Info.plist > build/Shots.app/Contents/Info.plist
defaults delete app.mica.notes.shots 2>/dev/null
rm -rf build/flows && mkdir -p build/flows && cp -R "$1" build/flows/Notes
rm -rf build/looks && mkdir -p build/looks && cp -R "$1" build/looks/Notes
for D in shots flows looks; do python3 - "$1" "$PWD/build/$D" <<'P'
import json,sys,os
src,out=sys.argv[1].rstrip('/'),sys.argv[2]; old=os.path.join(os.path.dirname(src),'config.json')
c=json.load(open(old)) if os.path.exists(old) else {}
c['roots']=[out+'/Notes']; c['notes']={k.replace(src,out+'/Notes').replace('NOTES',out+'/Notes',1) if k.startswith(('NOTES',src)) else k:v for k,v in c.get('notes',{}).items()}
json.dump(c,open(out+'/config.json','w'))
P
done
# The same program under another name, so the two do not share their settings.
rm -rf build/Flows.app && cp -R build/Shots.app build/Flows.app
sed -i '' 's/mica.shots/mica.flows/' build/Flows.app/Contents/Info.plist
defaults delete app.mica.notes.flows 2>/dev/null
MICA_CONFIG=$PWD/build/flows/config.json build/Flows.app/Contents/MacOS/Shots $PWD/build/flows flows &
rm -rf build/Looks.app && cp -R build/Shots.app build/Looks.app
sed -i '' 's/mica.shots/mica.looks/' build/Looks.app/Contents/Info.plist
defaults delete app.mica.notes.looks 2>/dev/null
MICA_HALF=1 MICA_CONFIG=$PWD/build/looks/config.json build/Looks.app/Contents/MacOS/Shots $PWD/build/looks &
MICA_CONFIG=$PWD/build/shots/config.json build/Shots.app/Contents/MacOS/Shots $PWD/build/shots
wait
mv build/looks/style-*.png build/shots/
ls build/shots/*.png
