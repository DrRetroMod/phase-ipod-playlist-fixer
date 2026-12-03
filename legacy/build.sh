#!/bin/sh
# Build the version for Intel Macs with OS X 10.10 or later (no SwiftUI, no Swift runtime).
set -e
cd "$(dirname "$0")/.."
APP="build-legacy/Phase Playlist Fixer (OS X 10.10+).app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
FLAGS="-arch x86_64 -O2 -mmacosx-version-min=10.10 -Wall -Wno-deprecated-declarations -Werror=unguarded-availability -Werror=unguarded-availability-new"
# flat namespace: some system classes live in different libraries on old systems
clang $FLAGS -Wl,-flat_namespace -framework Cocoa -lz -o "$APP/Contents/MacOS/Phase Playlist Fixer" legacy/main.m
clang $FLAGS -framework Accelerate -o "$APP/Contents/Resources/phase_analyze" helper/phase_analyze.c
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Phase Playlist Fixer</string>
  <key>CFBundleIdentifier</key><string>io.github.phase-ipod-playlist-fixer.legacy</string>
  <key>CFBundleExecutable</key><string>Phase Playlist Fixer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.3</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>LSMinimumSystemVersion</key><string>10.10</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
echo "built $APP"
