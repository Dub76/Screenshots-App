#!/bin/zsh
# Builds Screenshots.app into /Applications.
set -euo pipefail
cd "${0:A:h}"
APP="/Applications/Screenshots.app"
# Earlier builds went to ~/Applications; remove that copy so only one app exists.
rm -rf "$HOME/Applications/Screenshots.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library main.swift editor.swift gallery_model.swift stitch.swift scroll_capture.swift update.swift -o "$APP/Contents/MacOS/Screenshots"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.dub76.screenshots</string>
  <key>CFBundleName</key><string>Screenshots</string>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleExecutable</key><string>Screenshots</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
EOF
# Version from the newest tag (v1.2.0 -> 1.2.0), build number = commit count; both only ever grow.
version=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)
plutil -insert CFBundleShortVersionString -string "${version:-1.0}" "$APP/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
# For the update check (update.swift): built commit, GitHub repository and this folder, which an update pulls and rebuilds.
commit=$(git rev-parse HEAD 2>/dev/null || true)
repo=$(git remote get-url origin 2>/dev/null | sed -nE 's#^.*github\.com[:/]([^/]+/[^/]+)$#\1#p' | sed 's/\.git$//')
if [[ -n "$commit" && -n "$repo" ]]; then
  plutil -insert GitCommit -string "$commit" "$APP/Contents/Info.plist"
  plutil -insert GitHubRepo -string "$repo" "$APP/Contents/Info.plist"
  plutil -insert SourceFolder -string "$PWD" "$APP/Contents/Info.plist"
fi
# Icon: Icon/AppIcon.icon -> Resources/Assets.car + AppIcon.icns, rebuilt when it changed.
car=Resources/Assets.car
if [[ ! -f "$car" || -n "$(find Icon/AppIcon.icon -newer "$car" | head -1)" ]]; then tools/make_icon.sh; fi
mkdir -p "$APP/Contents/Resources"
cp -X "$car" Resources/AppIcon.icns "$APP/Contents/Resources/"
# A stable identity keeps the Screen Recording permission across rebuilds; ad-hoc ("-") loses it every build.
# First choice: the app's own certificate (tools/make_signing_cert.sh), then an Apple Development certificate.
identities=$(security find-identity -v -p codesigning)
identity=$(print -r -- "$identities" | awk -F'"' '$2 == "Screenshots Signing" {print $2; exit}')
[[ -n "$identity" ]] || identity=$(print -r -- "$identities" | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$APP"
echo "Signiert mit: ${identity:-ad-hoc (Berechtigungen gehen bei jedem Build verloren)}"
echo "Gebaut: $APP"
