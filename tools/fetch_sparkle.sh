#!/bin/zsh
# Downloads the pinned Sparkle release into vendor/Sparkle (not in git) and checks its SHA-256.
# Only the DMG build (SPARKLE=1 ./build.sh) needs it; the normal build and the tests stay without dependencies.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=2.10.1
SHA256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
DIR=vendor/Sparkle
[[ "$(cat "$DIR/.version" 2>/dev/null)" == "$VERSION" ]] && exit 0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz"
echo "$SHA256  $tmp/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null \
  || { echo "Prüfsumme von Sparkle $VERSION stimmt nicht." >&2; exit 1; }
rm -rf "$DIR"
mkdir -p "$DIR"
tar -xJf "$tmp/sparkle.tar.xz" -C "$DIR"
echo "$VERSION" > "$DIR/.version"
echo "Sparkle $VERSION in $DIR"
