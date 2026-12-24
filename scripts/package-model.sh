#!/bin/sh
# Maintainers: package-model.sh CompactStems.mlmodelc CompactStems.mlpackage
# Writes the release archives, with the license notices, to dist/ and pins the checksum.
set -eu
compiled="$1"; package="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
mkdir -p "$root/dist"
pack() {
    mkdir "$work/$2"
    cp "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md" "$root/MODEL_CARD.md" "$work/$2/"
    ditto --noextattr --noqtn "$1" "$work/$2/$2"
    chmod -R u=rwX,go=rX "$work/$2"
    (cd "$work/$2" && zip -qrX "$work/$2.zip" .)
    mv "$work/$2.zip" "$root/dist/$2.zip"
}
pack "$compiled" CompactStems.mlmodelc
pack "$package" CompactStems.mlpackage
sum="$(shasum -a 256 "$root/dist/CompactStems.mlmodelc.zip" | cut -d' ' -f1)"
sed -i '' "s/^sha256=.*/sha256=$sum/" "$root/scripts/download-model.sh"
(cd "$root/dist" && shasum -a 256 ./*.zip)
