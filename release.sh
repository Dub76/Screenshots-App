#!/bin/zsh
# Builds a release for GitHub: the universal app with Sparkle (SPARKLE=1 ./build.sh), a DMG with a link to
# Programme, its .sha256, and appcast.xml signed with the EdDSA key from the keychain (account screenshots-app).
# Run on a clean main at a tag vX.Y.Z. Publishing stays manual (README); pushing the tag also runs release.yml,
# which builds the same on GitHub Actions and uploads it as a draft release.
set -euo pipefail
cd "${0:A:h}"
tag=$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null) \
  || { echo "HEAD hat kein Versions-Tag. Erst taggen, z. B.: git tag v1.1.0" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Die Arbeitskopie hat Änderungen; ein Release baut nur einen sauberen Stand." >&2; exit 1; }
# Every release must carry the same signature, or users lose their permissions after an update.
security find-identity -v -p codesigning | grep -qF '"Screenshots Signing"' \
  || { echo "Zertifikat „Screenshots Signing“ fehlt (tools/make_signing_cert.sh oder Sicherung einspielen)." >&2; exit 1; }
repo=$(git remote get-url origin | sed -nE 's#^.*github\.com[:/]([^/]+/[^/]+)$#\1#p' | sed 's/\.git$//')
version=${tag#v}
name="Screenshots-$version"
out="dist/$version"
rm -rf "$out"
mkdir -p "$out"

SPARKLE=1 APP="$out/app/Screenshots.app" ./build.sh
plist="$out/app/Screenshots.app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" ]] || { echo "Version in Info.plist passt nicht zu $tag." >&2; exit 1; }
archs=$(lipo -archs "$out/app/Screenshots.app/Contents/MacOS/Screenshots")
[[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || { echo "Kein Universal-Build ($archs)." >&2; exit 1; }

# DMG: the app and a link to /Applications, named as Finder shows it in German.
ln -s /Applications "$out/app/Programme"
hdiutil create -quiet -volname "Screenshots $version" -srcfolder "$out/app" -format UDZO -ov "$out/$name.dmg"
codesign --force --sign "Screenshots Signing" "$out/$name.dmg"
(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")

# Release notes for Sparkle's update window: the commit titles since the previous tag, newest first.
prev=$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$tag^" 2>/dev/null || true)
{
  echo "<h2>Screenshots $version</h2><ul>"
  git log --no-merges --format=%s ${prev:+$prev..}$tag | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's#.*#<li>&</li>#'
  echo "</ul>"
} > "$out/$name.html"

# appcast.xml for releases/latest/download/appcast.xml: only this version, which Sparkle needs to offer the update.
mkdir "$out/appcast"
cp "$out/$name.dmg" "$out/$name.html" "$out/appcast/"
# The EdDSA key comes from the keychain, or on GitHub Actions from a file (SPARKLE_ED_KEY_FILE, release.yml).
key=(--account screenshots-app)
[[ -z "${SPARKLE_ED_KEY_FILE:-}" ]] || key=(--ed-key-file "$SPARKLE_ED_KEY_FILE")
vendor/Sparkle/bin/generate_appcast "${key[@]}" --embed-release-notes \
  --download-url-prefix "https://github.com/$repo/releases/download/$tag/" "$out/appcast"
mv "$out/appcast/appcast.xml" "$out/appcast.xml"
rm -rf "$out/appcast"

echo "Release $tag fertig in $out:"
ls -1 "$out"/*.dmg "$out"/*.sha256 "$out"/appcast.xml
