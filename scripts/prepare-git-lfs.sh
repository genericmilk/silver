#!/bin/bash
set -euo pipefail

# Pin and verify the upstream binaries; the app never installs software at runtime.
project_root="$(cd "$(dirname "$0")/.." && pwd)"
version="3.8.1"
cache="$project_root/build/dependencies/git-lfs/$version"
mkdir -p "$cache"
if [[ ! -x "$cache/git-lfs" ]]; then
    for architecture in arm64 amd64; do
        case "$architecture" in
            arm64) checksum="0ba10e897e0496412cd86eacaed4ed554c97ddc29bc5c709d28faa5eaaa2222c" ;;
            amd64) checksum="4292b3518e717e53c20a6c2c0696e2069a21e97500ad14b80b06bd52de8f3b72" ;;
        esac
        archive="$cache/$architecture.zip"
        /usr/bin/curl --fail --location --retry 3 --silent --show-error \
            "https://github.com/git-lfs/git-lfs/releases/download/v$version/git-lfs-darwin-$architecture-v$version.zip" -o "$archive"
        echo "$checksum  $archive" | /usr/bin/shasum -a 256 --check --status
        mkdir -p "$cache/$architecture"
        /usr/bin/ditto -x -k "$archive" "$cache/$architecture"
    done
    /usr/bin/lipo -create "$cache/arm64/git-lfs-$version/git-lfs" "$cache/amd64/git-lfs-$version/git-lfs" -output "$cache/git-lfs.tmp"
    chmod 755 "$cache/git-lfs.tmp"
    mv "$cache/git-lfs.tmp" "$cache/git-lfs"
fi

if [[ ! -f "$cache/LICENSE.md" ]]; then
    /usr/bin/curl --fail --location --retry 3 --silent --show-error \
        "https://raw.githubusercontent.com/git-lfs/git-lfs/v$version/LICENSE.md" -o "$cache/LICENSE.md"
fi
echo "4fae9062ab5cdd5fb15486b728534d8aded8b4ae9d84b6d66a956f5162c366b6  $cache/LICENSE.md" | /usr/bin/shasum -a 256 --check --status

if [[ "${1:-}" == "--prepare-only" ]]; then
    echo "$cache/git-lfs"
    exit 0
fi

helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$helpers" "$resources"
/usr/bin/ditto "$cache/git-lfs" "$helpers/git-lfs"
/usr/bin/ditto "$cache/LICENSE.md" "$resources/GitLFS-LICENSE.md"
/usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$helpers/git-lfs"
