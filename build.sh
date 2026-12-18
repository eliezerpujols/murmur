#!/bin/zsh
# Builds Murmur.app and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=.build/Murmur.app   # staged inside .build so Spotlight never offers a second copy
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Murmur "$APP/Contents/MacOS/Murmur"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/MenuIcons/*.svg "$APP/Contents/Resources/"
# A stable signing identity keeps Microphone/Accessibility grants across rebuilds.
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"
mkdir -p ~/Applications
pkill -x Murmur 2>/dev/null || true
for _ in {1..50}; do pgrep -x Murmur >/dev/null || break; sleep 0.1; done
rm -rf ~/Applications/Murmur.app
cp -R "$APP" ~/Applications/Murmur.app
rm -rf "$APP"
open ~/Applications/Murmur.app
echo "Installed ~/Applications/Murmur.app (signed with: ${IDENTITY:-ad-hoc})"
