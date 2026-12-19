#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=NitPick.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS
swiftc -O main.swift -o $APP/Contents/MacOS/NitPick
mkdir -p $APP/Contents/Resources && cp "Check Grade Settings.py" $APP/Contents/Resources/
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>NitPick</string>
<key>CFBundleIdentifier</key><string>local.nitpick</string>
<key>CFBundleExecutable</key><string>NitPick</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL
codesign --force --sign - $APP
echo built $APP
