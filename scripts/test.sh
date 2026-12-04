#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
lfs_binary="$(/bin/bash scripts/prepare-git-lfs.sh --prepare-only)"
export PATH="$(dirname "$lfs_binary"):$PATH"
swift test "$@"
