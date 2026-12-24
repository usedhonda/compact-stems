#!/bin/sh
# Downloads the model into model/ and checks it. Set COMPACT_STEMS_ZIP to use a local copy instead.
set -eu
version=v0.1.0
sha256=abbe1cc7b0f28c2e910faba11099e290245a85b480dda09092e9141356ead05f
url="https://github.com/usedhonda/compact-stems/releases/download/$version/CompactStems.mlmodelc.zip"

cd "$(dirname "$0")/.."
if [ -e model/CompactStems.mlmodelc ]; then
    echo "model/CompactStems.mlmodelc already exists. Move it away to download again." >&2
    exit 1
fi
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
if [ -n "${COMPACT_STEMS_ZIP:-}" ]; then
    cp "$COMPACT_STEMS_ZIP" "$work/model.zip"
else
    curl --fail --location --silent --show-error --output "$work/model.zip" "$url"
fi
echo "$sha256  $work/model.zip" | shasum -a 256 --check --quiet
mkdir -p model
ditto -x -k "$work/model.zip" model
echo "Installed model/CompactStems.mlmodelc"
