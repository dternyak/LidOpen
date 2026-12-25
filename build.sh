#!/bin/sh
# Builds LidOpen.app here. Needs Xcode or its command line tools.
set -e
cd "$(dirname "$0")"
app=LidOpen.app/Contents
mkdir -p $app/MacOS $app/Resources
if [ ! -f AppIcon.icns ]; then
  t=$(mktemp -d); mkdir "$t/i.iconset"
  swift icon.swift "$t/icon.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$t/icon.png" --out "$t/i.iconset/icon_${s}x$s.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$t/icon.png" --out "$t/i.iconset/icon_${s}x$s@2x.png" >/dev/null
  done
  iconutil -c icns "$t/i.iconset" -o AppIcon.icns
fi
cp Info.plist $app/Info.plist
cp AppIcon.icns $app/Resources/
swiftc -O -target "$(uname -m)-apple-macos14.0" main.swift -o $app/MacOS/LidOpen
codesign --force -s - LidOpen.app
echo "Built LidOpen.app"
