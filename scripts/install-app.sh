#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
build_output="${PASTE2_BUILD_OUTPUT:-$project_root/dist/local-install}"
artifacts_dir="${PASTE2_ARTIFACTS:-$project_root/artifacts/local-install}"
mkdir -p "$artifacts_dir"
artifacts_dir="$(cd "$artifacts_dir" && pwd)"

# Build independently while the installed application keeps recording.
bash scripts/build-app.sh release "$build_output"
app_source="$(cd "$build_output" && pwd)/Paste2.app"
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app > "$artifacts_dir/before.json"
xcrun swift scripts/install-app.swift "$app_source" "$artifacts_dir"

# Startup and the initial database reload can finish after Launch Services returns.
for attempt in {1..30}; do
    if xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
        --bundle-id local.paste2.app --expect-app /Applications/Paste2.app --require-visible \
        > "$artifacts_dir/after.json"; then
        echo "Installed and running: /Applications/Paste2.app"
        echo "Validation: $artifacts_dir"
        exit 0
    fi
    sleep 0.2
done
echo "Installed, but the visible window check did not pass. See $artifacts_dir/after.json" >&2
exit 1
