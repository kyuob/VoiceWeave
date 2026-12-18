#!/bin/bash
set -euo pipefail
umask 022
base="$(cd "$(dirname "$0")/.." && pwd)"
scratch="${1:-$base/.build}"
name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$base/Info.plist")"
exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$base/Info.plist")"
icon="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$base/Info.plist")"
dest="${2:-$base/output/$name.app}"
if [[ "$dest" != *.app || -e "$dest" || -L "$dest" ]]; then
    echo "Choose an unused .app destination" >&2
    exit 1
fi
mkdir -p "$scratch" "$(dirname "$dest")"
swift build --package-path "$base" --scratch-path "$scratch" -c release --product "$exe"
bin="$(swift build --package-path "$base" --scratch-path "$scratch" -c release --show-bin-path)"
temp="$(mktemp -d "$(dirname "$dest")/.bundle.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
app="$temp/$name.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
install -m 755 "$bin/$exe" "$app/Contents/MacOS/$exe"
/usr/bin/strip -S "$app/Contents/MacOS/$exe"
install -m 644 "$base/Info.plist" "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
swift "$base/scripts/icon.swift" "$temp/$icon.iconset"
/usr/bin/iconutil -c icns "$temp/$icon.iconset" -o "$app/Contents/Resources/$icon.icns"
for lang in en ko; do
    mkdir -p "$app/Contents/Resources/$lang.lproj"
    table="$base/Resources/$lang.lproj/InfoPlist.strings"
    /usr/bin/plutil -lint "$table"
    install -m 644 "$table" "$app/Contents/Resources/$lang.lproj/InfoPlist.strings"
done
for note in PRIVACY.md NOTICE.md LICENSE; do
    install -m 644 "$base/$note" "$app/Contents/Resources/$note"
done
/usr/bin/codesign --force --sign - --options runtime --timestamp=none "$app"
/usr/bin/codesign --verify --strict --deep "$app"
mv -n "$app" "$dest"
[[ ! -d "$app" ]]
echo "$dest"
