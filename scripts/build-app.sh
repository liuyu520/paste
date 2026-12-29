#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo "Usage: $0 [debug|release] [output-directory]" >&2; exit 2 ;; esac
output_dir="${2:-$project_root/dist}"
# Explicit identities must remain explicit: never fall back to ad-hoc after a
# missing/locked certificate. This also applies through make install/package.
signing_identity="${CODESIGN_IDENTITY--}"
if [ -z "$signing_identity" ]; then
    echo "CODESIGN_IDENTITY must be a certificate name/SHA-1, or '-' for ad-hoc signing." >&2
    exit 2
fi
if [ "$signing_identity" != "-" ]; then
    identities="$(security find-identity -v -p codesigning)"
    signing_hash="$(printf '%s\n' "$identities" | awk -v wanted="$signing_identity" '
        $1 ~ /^[0-9]+\)$/ {
            hash = $2; name = $0; sub(/^[^"]*"/, "", name); sub(/"[[:space:]]*$/, "", name)
            if (tolower(hash) == tolower(wanted) || name == wanted) { matches++; chosen = hash }
        }
        END { if (matches == 1) print chosen; else exit 1 }
    ')" || {
        echo "Signing identity is missing or ambiguous: $signing_identity. Use a valid certificate SHA-1." >&2
        exit 1
    }
    signing_identity="$signing_hash"
fi
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
cd "$project_root"
# Xcode's SwiftPM backend generates relocatable resource accessors that search
# Contents/Resources, compatible with the standard signed macOS bundle layout.
swift build --build-system xcode --arch arm64 -c "$configuration" --product Paste2 -j 8
binary_dir="$(swift build --build-system xcode --arch arm64 -c "$configuration" --show-bin-path)"
app_dir="$output_dir/Paste2.app"
staging_root="$(mktemp -d "$output_dir/.Paste2-staging.XXXXXX")"
trap 'rm -rf "$staging_root"' EXIT
staging_dir="$staging_root/Paste2.app"
mkdir -p "$staging_dir/Contents/MacOS" "$staging_dir/Contents/Resources"
cp -X "$binary_dir/Paste2" "$staging_dir/Contents/MacOS/Paste2"
cp -X Resources/Info.plist "$staging_dir/Contents/Info.plist"
build_date="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
build_revision="$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git status --porcelain -- Sources Resources Package.swift Package.resolved scripts/build-app.sh 2>/dev/null)" ]; then
    build_revision="$build_revision-dirty"
fi
plutil -insert Paste2BuildDate -string "$build_date" "$staging_dir/Contents/Info.plist"
plutil -insert Paste2BuildRevision -string "$build_revision" "$staging_dir/Contents/Info.plist"
cp -X THIRD_PARTY_NOTICES.md "$staging_dir/Contents/Resources/THIRD_PARTY_NOTICES.md"
if [ ! -f Resources/AppIcon.icns ]; then
    xcrun swift scripts/make-icon.swift
    iconutil --convert icns artifacts/AppIcon.iconset --output Resources/AppIcon.icns
fi
cp -X Resources/AppIcon.icns "$staging_dir/Contents/Resources/AppIcon.icns"
# Keep dependency resource bundles inside the standard macOS resource directory.
for resource_bundle in "$binary_dir"/*.bundle; do
    [ -d "$resource_bundle" ] || continue
    cp -RX "$resource_bundle" "$staging_dir/Contents/Resources/"
done
# AppleDouble files on exFAT become xattrs when moved to APFS. They must not enter the resource seal.
find "$staging_dir" -type f -name '._*' -delete
codesign --force --deep --sign "$signing_identity" "$staging_dir"
codesign --verify --deep --strict "$staging_dir"
if [ -e "$app_dir" ]; then
    # Refuse to replace a running executable; never terminate another app or user session.
    if pgrep -f "^$app_dir/Contents/MacOS/Paste2([[:space:]]|$)" >/dev/null; then
        echo "Paste2 is running. Quit Paste2 from its menu, then rerun this script." >&2
        exit 1
    fi
    rm -rf "$app_dir"
fi
mv "$staging_dir" "$app_dir"
echo "Built: $app_dir"
