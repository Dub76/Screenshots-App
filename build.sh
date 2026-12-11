#!/bin/zsh
# Builds Screenshots.app into /Applications. It updates itself from this clone (git pull + build.sh, update.swift).
# SPARKLE=1 APP=<path> ./build.sh builds the app for the DMG instead: it updates through Sparkle and the
# appcast of the GitHub releases, and knows nothing about this clone.
set -euo pipefail
cd "${0:A:h}"
APP="${APP:-/Applications/Screenshots.app}"
SPARKLE="${SPARKLE:-}"
# EdDSA key that signs the updates (vendor/Sparkle/bin/generate_keys; the private key is in the keychain).
SPARKLE_PUBLIC_KEY="nYHBaf0mg/HRokMWRvVJ5RtTjfDdLF0/h4phAhgV0ew="
# Earlier builds went to ~/Applications; remove that copy so only one app exists.
[[ -n "$SPARKLE" ]] || rm -rf "$HOME/Applications/Screenshots.app"
mkdir -p "$APP/Contents/MacOS"
flags=()
if [[ -n "$SPARKLE" ]]; then
  tools/fetch_sparkle.sh
  flags=(-D SPARKLE -F vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
sources=(main.swift store.swift gallery.swift preview.swift settings.swift editor.swift gallery_model.swift stitch.swift scroll_capture.swift update.swift pin.swift video.swift)
if [[ -n "$SPARKLE" ]]; then
  # The DMG is for any Mac: Apple silicon and Intel in one binary (Sparkle.framework is universal already).
  bin=$(mktemp -d)
  for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -parse-as-library -target $arch-apple-macos14.0 "${flags[@]}" $sources -o "$bin/$arch"
  done
  lipo -create "$bin/arm64" "$bin/x86_64" -output "$APP/Contents/MacOS/Screenshots"
  rm -rf "$bin"
else
  swiftc -O -swift-version 5 -parse-as-library $sources -o "$APP/Contents/MacOS/Screenshots"
fi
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
  <key>NSMicrophoneUsageDescription</key><string>Bildschirmvideos mit Ton vom Mikrofon aufnehmen (nur wenn „Mit Mikrofon“ eingeschaltet ist).</string>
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
if [[ -n "$SPARKLE" ]]; then
  [[ -n "$repo" ]] || { echo "Kein GitHub-Repository als origin, Sparkle braucht es für den Appcast." >&2; exit 1; }
  plutil -insert SUFeedURL -string "https://github.com/$repo/releases/latest/download/appcast.xml" "$APP/Contents/Info.plist"
  plutil -insert SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
  plutil -insert SUEnableAutomaticChecks -bool YES "$APP/Contents/Info.plist"
elif [[ -n "$commit" && -n "$repo" ]]; then
  plutil -insert GitCommit -string "$commit" "$APP/Contents/Info.plist"
  plutil -insert GitHubRepo -string "$repo" "$APP/Contents/Info.plist"
  plutil -insert SourceFolder -string "$PWD" "$APP/Contents/Info.plist"
fi
# Icon: Icon/AppIcon.icon -> Resources/Assets.car + AppIcon.icns, rebuilt when it changed.
car=Resources/Assets.car
if [[ ! -f "$car" || -n "$(find Icon/AppIcon.icon -newer "$car" | head -1)" ]]; then tools/make_icon.sh; fi
mkdir -p "$APP/Contents/Resources"
cp -X "$car" Resources/AppIcon.icns "$APP/Contents/Resources/"
# Sparkle.framework into the bundle. The app is not sandboxed, so Sparkle's XPC services are not needed.
fw="$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks"
if [[ -n "$SPARKLE" ]]; then
  mkdir -p "$APP/Contents/Frameworks"
  ditto vendor/Sparkle/Sparkle.framework "$fw"
  rm -rf "$fw/Versions/Current/XPCServices" "$fw/XPCServices"
  cp vendor/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
fi
# A stable identity keeps the Screen Recording permission across rebuilds; ad-hoc ("-") loses it every build.
# First choice: the app's own certificate (tools/make_signing_cert.sh), then an Apple Development certificate.
identities=$(security find-identity -v -p codesigning)
identity=$(print -r -- "$identities" | awk -F'"' '$2 == "Screenshots Signing" {print $2; exit}')
[[ -n "$identity" ]] || identity=$(print -r -- "$identities" | awk -F'"' '/Apple Development/ {print $2; exit}')
# Inside out, without --deep: Sparkle's helpers, the framework, then the app.
if [[ -n "$SPARKLE" ]]; then
  for part in "$fw/Versions/Current/Autoupdate" "$fw/Versions/Current/Updater.app" "$fw"; do
    codesign --force --sign "${identity:--}" "$part"
  done
fi
codesign --force --sign "${identity:--}" "$APP"
echo "Signiert mit: ${identity:-ad-hoc (Berechtigungen gehen bei jedem Build verloren)}"
echo "Gebaut: $APP"
