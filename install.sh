#!/bin/bash
# Installs the newest Dapplegrim release into Applications and opens it.
#
#   curl -fsSL https://raw.githubusercontent.com/suryodayach/dapplegrim/main/install.sh | bash
#
# Set DAPPLEGRIM_DIR to install somewhere else.
set -euo pipefail

url="https://github.com/suryodayach/dapplegrim/releases/latest/download/Dapplegrim.zip"

[ "$(uname)" = Darwin ] || { echo "Dapplegrim is a Mac app, and this is not a Mac."; exit 1; }
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || { echo "Dapplegrim needs macOS 14 or later. This Mac has $(sw_vers -productVersion)."; exit 1; }

dest="${DAPPLEGRIM_DIR:-/Applications}"
if [ -z "${DAPPLEGRIM_DIR:-}" ] && [ ! -w "$dest" ]; then dest="$HOME/Applications"; fi
mkdir -p "$dest"
app="$dest/Dapplegrim.app"

# Replacing an app while it runs leaves it half old and half new.
if pgrep -f "$app/Contents/MacOS/Dapplegrim" >/dev/null; then
  echo "Dapplegrim is running. Quit it, then run this again."
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "Downloading Dapplegrim..."
curl -fL --progress-bar -o "$tmp/Dapplegrim.zip" "$url"
ditto -xk "$tmp/Dapplegrim.zip" "$tmp/unpacked"
new="$tmp/unpacked/Dapplegrim.app"

id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$new/Contents/Info.plist" 2>/dev/null || true)
[ "$id" = org.dapplegrim.Dapplegrim ] || { echo "The download is not Dapplegrim, so nothing was installed."; exit 1; }
codesign --verify --strict "$new" 2>/dev/null || { echo "The download is damaged, so nothing was installed."; exit 1; }
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$new/Contents/Info.plist")

rm -rf "$app"
ditto "$new" "$app"
# macOS blocks apps that are marked as downloaded and that Apple has not checked.
# curl does not add that mark. This clears it in case something else did.
xattr -dr com.apple.quarantine "$app" 2>/dev/null || true

echo "Installed Dapplegrim $version in $dest."
for old in /Applications/Droidferry.app "$HOME/Applications/Droidferry.app"; do
  if [ -d "$old" ]; then echo "Dapplegrim is the new name of Droidferry. You can move $old to the Trash."; fi
done
open "$app"
