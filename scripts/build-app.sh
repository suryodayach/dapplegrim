#!/bin/bash
# Builds dist/Dapplegrim.app. UNIVERSAL=1 adds Intel. ZIP=1 also makes the two zips a release needs. SIGN_IDENTITY signs for distribution.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release); [ "${UNIVERSAL:-0}" = 1 ] && flags+=(--arch arm64 --arch x86_64)
swift build "${flags[@]}" --product Dapplegrim
app=dist/Dapplegrim.app
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp "$(swift build "${flags[@]}" --show-bin-path)/Dapplegrim" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.dapplegrim.Dapplegrim</string>
<key>CFBundleName</key><string>Dapplegrim</string>
<key>CFBundleExecutable</key><string>Dapplegrim</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-0.4.0}</string>
<key>CFBundleVersion</key><string>6</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>File to send to the phone</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>None</string>
<key>LSItemContentTypes</key><array><string>public.item</string><string>public.data</string><string>public.folder</string></array>
</dict></array>
<key>NSDownloadsFolderUsageDescription</key><string>Dapplegrim saves files from your phone here.</string>
<key>NSDesktopFolderUsageDescription</key><string>Dapplegrim copies files between your phone and the Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Dapplegrim copies files between your phone and Documents.</string>
</dict></plist>
P
# Debug info names the folders of whoever built it.
strip -S "$app/Contents/MacOS/Dapplegrim"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $app"
if [ "${ZIP:-0}" = 1 ]; then
  zip="dist/Dapplegrim-${VERSION:-0.4.0}.zip"
  rm -f "$zip"; ditto -c -k --keepParent "$app" "$zip"
  # The README's download link asks for this name, so every release needs both files.
  cp "$zip" dist/Dapplegrim.zip
  echo "Built $zip and dist/Dapplegrim.zip"
fi
