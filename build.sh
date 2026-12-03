#!/bin/sh
# Build "Phase (iPod Game) Playlist Fixer.app" (universal app; the analyzer helper is x86_64 and runs under Rosetta).
set -e
cd "$(dirname "$0")"
APP="build/Phase (iPod Game) Playlist Fixer.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos13.0" \
    -o "build/PlaylistFixer-$arch" Sources/*.swift
done
lipo -create build/PlaylistFixer-arm64 build/PlaylistFixer-x86_64 -output "$APP/Contents/MacOS/Phase Playlist Fixer"
rm build/PlaylistFixer-*

clang -arch x86_64 -O2 -Wall -mmacosx-version-min=11.0 -framework Accelerate \
  -o "$APP/Contents/Resources/phase_analyze" helper/phase_analyze.c
cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # regenerate: swift tools/make_icon.swift Resources/AppIcon.icns

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Phase Playlist Fixer</string>
  <key>CFBundleDisplayName</key><string>Phase (iPod Game) Playlist Fixer</string>
  <key>CFBundleIdentifier</key><string>io.github.phase-ipod-playlist-fixer</string>
  <key>CFBundleExecutable</key><string>Phase Playlist Fixer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
codesign --force --deep --sign - "$APP"   # ad-hoc signature
echo "built $APP"
