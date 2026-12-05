#!/bin/bash
# Rebuilds Becca's store on the demo host from the newest copy of her PC1
# store the owner uploaded to var/cutover (beccas-bargains-*.tgz), only when
# the owner asks (run on the host, or by the rebuild-becca workflow once it is
# added). Deploys never run it. The
# rebuild wipes her store and builds it again, so every run starts fresh.
set -euo pipefail

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

if [[ ! -f .env ]]; then
    echo "rebuild-becca: .env is missing" >&2
    exit 1
fi
php_bin=/opt/plesk/php/8.5/bin/php
if [[ ! -x "$php_bin" ]]; then
    echo "rebuild-becca: ${php_bin} is missing" >&2
    exit 1
fi

archive=$(ls -1 "${root}"/var/cutover/beccas-bargains-*.tgz 2>/dev/null | sort | tail -n1 || true)
if [[ -z "$archive" ]]; then
    echo "rebuild-becca: no copy of Becca's PC1 store in var/cutover; upload beccas-bargains-snapshot-<time>.tgz there in Plesk, then run this again" >&2
    exit 1
fi
chmod 600 "$archive"

# Only one snapshot folder of manifest.json and table files is unpacked. (The
# listing is read whole: cutting it short would fail tar under pipefail.)
snapshot=""
while IFS= read -r entry; do
    if [[ ! "$entry" =~ ^(snapshot-[0-9]{8}T[0-9]{6}Z)/((manifest\.json)|(tables/?)|(tables/[a-z0-9_]+\.[a-z0-9_]+\.ndjson))?$ ]]; then
        echo "rebuild-becca: ${archive} holds an unexpected entry; not loaded" >&2
        exit 1
    fi
    if [[ -z "$snapshot" ]]; then
        snapshot="${BASH_REMATCH[1]}"
    elif [[ "${BASH_REMATCH[1]}" != "$snapshot" ]]; then
        echo "rebuild-becca: ${archive} holds more than one snapshot; not loaded" >&2
        exit 1
    fi
done < <(tar -tzf "$archive")
if [[ -z "$snapshot" ]]; then
    echo "rebuild-becca: ${archive} is empty; not loaded" >&2
    exit 1
fi

folder="${root}/var/cutover/beccas-bargains"
install -d -m 700 "$folder"
rm -rf -- "${folder:?}/${snapshot}"
tar -xzf "$archive" -C "$folder" --no-same-owner --no-same-permissions
find "$folder" -type d -exec chmod 700 {} + && find "$folder" -type f -exec chmod 600 {} +

echo "rebuild-becca: rebuilding Becca's store from $(basename "$archive")"
"$php_bin" "${root}/bin/cutover-rebuild.php" "${folder}/${snapshot}"
