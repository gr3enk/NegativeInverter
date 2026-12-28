#!/usr/bin/env bash
# Has Apple notarize a zip file. Usage: notarize.sh FILE.zip
#
# Needs an App Store Connect team key: APPLE_API_KEY (content of the .p8 file), APPLE_API_KEY_ID and
# APPLE_API_ISSUER_ID. A plain executable cannot be stapled, so macOS looks up the result online.
set -euo pipefail

key=$(mktemp)
trap 'rm -f "$key"' EXIT
printf '%s\n' "$APPLE_API_KEY" > "$key"
credentials=(--key "$key" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")

result=$(xcrun notarytool submit "$1" "${credentials[@]}" --wait --timeout 30m --output-format json)
echo "$result"
status=$(plutil -extract status raw -o - - <<< "$result")
if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$(plutil -extract id raw -o - - <<< "$result")" "${credentials[@]}" >&2 || true
    echo "Notarization failed: $status" >&2
    exit 1
fi
