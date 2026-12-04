#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

xcodebuild -quiet -project Silver.xcodeproj -scheme Silver -configuration Release \
    -destination 'generic/platform=macOS' 'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
    -derivedDataPath build/universal build

app="build/universal/Build/Products/Release/Silver.app"
for binary in "$app/Contents/MacOS/Silver" "$app/Contents/Helpers/git-lfs"; do
    architectures="$(/usr/bin/lipo -archs "$binary")"
    if [[ " $architectures " != *" arm64 "* || " $architectures " != *" x86_64 "* ]]; then
        echo "Missing a universal architecture in $binary: $architectures" >&2
        exit 1
    fi
done
/usr/bin/codesign --verify --deep --strict "$app"

if [[ ! -x build/dmg-tools/bin/python ]]; then
    python3 -m venv build/dmg-tools
fi
if ! build/dmg-tools/bin/python -c 'import dmgbuild' 2>/dev/null; then
    build/dmg-tools/bin/python -m pip install --disable-pip-version-check 'dmgbuild==2.0.0'
fi

# Finder uses a multi-resolution TIFF to keep the generated artwork sharp on Retina displays.
mkdir -p build/dmg-art dist
/usr/bin/sips -s format tiff -z 400 640 -s dpiWidth 72 -s dpiHeight 72 \
    assets/dmg/background.png --out build/dmg-art/background.tiff >/dev/null
/usr/bin/sips -s format tiff -z 800 1280 -s dpiWidth 144 -s dpiHeight 144 \
    assets/dmg/background.png --out build/dmg-art/background@2x.tiff >/dev/null

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
output="${1:-dist/Silver-$version-$(date +%Y-%m-%d).dmg}"
if [[ -e "$output" ]]; then
    echo "Output already exists: $output. Choose a different filename." >&2
    exit 1
fi
mkdir -p "$(dirname "$output")"
build/dmg-tools/bin/dmgbuild -s scripts/dmg-settings.py "Silver" "$output"
/usr/bin/hdiutil verify "$output"
build/dmg-tools/bin/python scripts/verify-dmg.py "$output"
/usr/bin/shasum -a 256 "$output" > "$output.sha256"
echo "Created $output"
