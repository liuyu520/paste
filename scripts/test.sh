#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
swift test -j 8
build_output="${PASTE2_BUILD_OUTPUT:-$project_root/dist}"
artifacts_dir="${PASTE2_ARTIFACTS:-$project_root/artifacts}"
bash scripts/build-app.sh debug "$build_output"
mkdir -p "$artifacts_dir"
# Running a relocated copy catches accidental dependencies on local build paths.
validation_dir="$(mktemp -d "${TMPDIR:-/tmp/}paste2-validation.XXXXXX")"
trap 'rm -rf "$validation_dir"' EXIT
ditto "$build_output/Paste2.app" "$validation_dir/Paste2.app"
codesign --verify --deep --strict "$validation_dir/Paste2.app"
PASTE2_ARTIFACTS="$artifacts_dir" "$validation_dir/Paste2.app/Contents/MacOS/Paste2" --self-test
