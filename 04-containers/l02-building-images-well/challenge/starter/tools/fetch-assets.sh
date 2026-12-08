#!/bin/sh
# Downloads the licensed geo database into DEST_DIR. Needs the vendor token, read from
# $ASSET_TOKEN, or from the file named by $ASSET_TOKEN_FILE, or from /run/secrets/asset_token.
set -eu
dest=${1:?usage: fetch-assets.sh DEST_DIR}
token=${ASSET_TOKEN:-}
if [ -z "$token" ] && [ -n "${ASSET_TOKEN_FILE:-}" ] && [ -r "$ASSET_TOKEN_FILE" ]; then
    token=$(cat "$ASSET_TOKEN_FILE")
fi
if [ -z "$token" ] && [ -r /run/secrets/asset_token ]; then
    token=$(cat /run/secrets/asset_token)
fi
case $token in
    ast_????????????????*) ;;
    *) echo "fetch-assets: no valid vendor token (want ast_...)" >&2; exit 1 ;;
esac
echo "fetch-assets: downloading geo database (large; this takes a while)..."
sleep 12    # stands in for the vendor download
mkdir -p "$dest"
printf 'geo-db v7 licensed\n' > "$dest/geo.db"
echo "fetch-assets: done"
