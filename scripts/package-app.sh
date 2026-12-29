#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"

# Build in the configured temporary directory without replacing dist/Paste2.app.
package_work="$(mktemp -d "${TMPDIR:-/tmp/}paste2-package.XXXXXX")"
trap 'rm -rf "$package_work"' EXIT
bash scripts/build-app.sh release "$package_work/build"
image_root="$package_work/image"
mkdir -p "$image_root"
mv "$package_work/build/Paste2.app" "$image_root/Paste2.app"
app_dir="$image_root/Paste2.app"

# External source volumes may not preserve Unix modes; normalize before shipping.
find "$app_dir" -type d -exec chmod 755 {} +
find "$app_dir" -type f -exec chmod 644 {} +
chmod 755 "$app_dir/Contents/MacOS/Paste2"
test "$(lipo -archs "$app_dir/Contents/MacOS/Paste2")" = arm64
codesign --verify --deep --strict "$app_dir"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
case "$version" in ''|*[!0-9.]*) echo "Invalid version: $version" >&2; exit 1 ;; esac
image_name="Paste2-$version-arm64.dmg"

ln -s /Applications "$image_root/Applications"
cp Resources/INSTALL.txt "$image_root/安装说明.txt"
COPYFILE_DISABLE=1 hdiutil create -volname "Paste2 $version" -srcfolder "$image_root" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 "$package_work/$image_name"
hdiutil verify "$package_work/$image_name"

mkdir -p dist
mv "$package_work/$image_name" "dist/$image_name"
cp Resources/INSTALL.txt "dist/Paste2-$version-安装说明.txt"
(
    cd dist
    shasum -a 256 "$image_name" > "$image_name.sha256"
)
echo "Packaged: $project_root/dist/$image_name"
if [ "${CODESIGN_IDENTITY--}" = "-" ]; then
    echo "Signing: ad-hoc (not Developer ID signed or notarized)"
else
    echo "Signing: configured certificate (this script does not notarize the app)"
fi
