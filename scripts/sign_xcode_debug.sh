#!/bin/zsh

set -euo pipefail

product_path="${BUILT_PRODUCTS_DIR:-}/ProjectResume"
if [[ ! -x "$product_path" ]]; then
    echo "warning: ProjectResume debug executable was not found at $product_path"
    exit 0
fi

identity_hash="$({ /usr/bin/security find-identity -v -p codesigning || true; } \
    | /usr/bin/awk '/Apple Development:/ { print $2; exit }')"

if [[ -z "$identity_hash" ]]; then
    echo "warning: No Apple Development signing identity is available; Full Disk Access may reset after rebuilds"
    exit 0
fi

/usr/bin/codesign \
    --force \
    --sign "$identity_hash" \
    --identifier "com.sirabdisalam.ProjectResume.Debug" \
    "$product_path"

