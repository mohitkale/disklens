#!/bin/bash
# Prepares a release without publishing anything:
#   1. builds a universal app with no developer identity (ad-hoc signed)
#   2. checks the version, both architectures, and that no name or team is in the signature
#   3. zips it into build/release with a SHA-256 file, then unzips and re-checks that copy
#   4. writes the version and checksum into Casks/disklens.rb
# Usage: scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "✗ $1" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Version '$VERSION' in Resources/Info.plist isn't x.y.z"
OUT=build/release
NAME="DiskLens-$VERSION-macOS.zip"

# Fails if the app is damaged, misses an architecture, or names whoever signed it.
check() {
  local app="$1" info
  codesign --verify --strict "$app" || fail "The signature of $app is broken"
  info="$(codesign -dvvv "$app" 2>&1)"
  grep -q '^Signature=adhoc$' <<<"$info" || fail "$app is signed with a developer identity; releases must not be"
  grep -q '^TeamIdentifier=not set$' <<<"$info" || fail "$app carries a team ID; releases must not"
  ! grep -q '^Authority=' <<<"$info" || fail "$app names a signing authority; releases must not"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$VERSION" ] || fail "$app isn't version $VERSION"
  lipo "$app/Contents/MacOS/DiskLens" -verify_arch arm64 x86_64 || fail "$app isn't universal"
}

CODESIGN_IDENTITY="-" scripts/build-app.sh
check build/DiskLens.app

mkdir -p "$OUT"
rm -f "$OUT/$NAME" "$OUT/$NAME.sha256"
ditto -c -k --keepParent build/DiskLens.app "$OUT/$NAME"
(cd "$OUT" && shasum -a 256 "$NAME" > "$NAME.sha256")
SHA="$(cut -d' ' -f1 "$OUT/$NAME.sha256")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ditto -x -k "$OUT/$NAME" "$TMP"
check "$TMP/DiskLens.app"

sed -i '' -E "s/^  version \".*\"$/  version \"$VERSION\"/; s/^  sha256 \".*\"$/  sha256 \"$SHA\"/" Casks/disklens.rb
grep -q "$SHA" Casks/disklens.rb || fail "Couldn't write the checksum into Casks/disklens.rb"

echo "✓ $OUT/$NAME ($(du -h "$OUT/$NAME" | cut -f1 | tr -d ' '))"
echo "✓ SHA-256 $SHA, written to Casks/disklens.rb"
echo "Nothing is published. Upload this exact zip: a rebuild has a different checksum."
