#!/bin/zsh
set -euo pipefail

if (( $# > 2 )); then
  print -u2 "Usage: zsh scripts/build-dmg.sh [app-path [output-directory]]"
  exit 2
fi

dist_dir="${SYNC_CLAUDE_DIST_DIR:-${0:A:h:h}/dist}"
app="${1:-$dist_dir/Sync Claude.app}"
out="${2:-$dist_dir}"
plist="$app/Contents/Info.plist"
identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
[[ "$identifier" == com.syncclaude.desktop && "$version" == <->.<->.<-> ]] || {
  print -u2 'Expected the Sync Claude app bundle with a numeric release version.'
  exit 1
}

arch="$(lipo -archs "$app/Contents/MacOS/SyncClaude")"
case "$arch" in
  arm64|x86_64) ;;
  'arm64 x86_64'|'x86_64 arm64') arch=universal ;;
  *) print -u2 "Unsupported executable architecture: $arch"; exit 1 ;;
esac

mkdir -p "$out"
image="$out/Sync-Claude-$version-macos-$arch.dmg"
[[ ! -e "$image" && ! -L "$image" ]] || { print -u2 "Output already exists: $image"; exit 1; }
staging="$(mktemp -d "$out/.build-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/root"
bundle="$staging/root/Sync Claude.app"
ditto "$app" "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
  xcrun stapler validate "$bundle"
  spctl --assess --type execute "$bundle"
fi
ln -s /Applications "$staging/root/Applications"

candidate="$staging/Sync Claude.dmg"
hdiutil create -quiet -fs HFS+ -format UDZO -volname 'Sync Claude' -srcfolder "$staging/root" "$candidate"
if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
  codesign --sign "$SIGNING_IDENTITY" --timestamp --identifier com.syncclaude.desktop.dmg "$candidate"
else
  codesign --sign - --identifier com.syncclaude.desktop.dmg "$candidate"
fi
codesign --verify --strict "$candidate"
hdiutil verify -quiet "$candidate"
mv -n "$candidate" "$image"
[[ ! -e "$candidate" ]] || { print -u2 "Output already exists: $image"; exit 1; }
print "Built: $image"
