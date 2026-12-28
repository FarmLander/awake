#!/bin/sh
# Сборка Awake под архитектуру этого Mac (arm64 или x86_64).
# Можно передать путь к выходному .app первым аргументом.
set -eu
cd "$(dirname "$0")"
APP="${1:-$HOME/Applications/Awake.app}"
ARCH="$(uname -m)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp alert.wav "$APP/Contents/Resources/alert.wav"
swiftc -O -target "$ARCH-apple-macos12.0" -framework AppKit -framework IOKit main.swift Awake.swift Lid.swift -o "$APP/Contents/MacOS/Awake"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.farmlander.awake</string>
  <key>CFBundleName</key><string>Awake</string>
  <key>CFBundleDisplayName</key><string>Не спать</string>
  <key>CFBundleExecutable</key><string>Awake</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "собрано: $APP"
