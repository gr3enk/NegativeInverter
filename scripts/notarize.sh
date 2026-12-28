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

field() { plutil -extract "$1" raw -o - -; }

id=$(xcrun notarytool submit "$1" "${credentials[@]}" --output-format json | field id)
echo "Submitted to Apple as $id, waiting for the result"
xcrun notarytool wait "$id" "${credentials[@]}" --timeout 20m || true # the status below decides

status=$(xcrun notarytool info "$id" "${credentials[@]}" --output-format json | field status)
case "$status" in
    Accepted) echo "Notarization accepted" ;;
    "In Progress")
        echo "::error::Apple is still processing submission $id. Nothing was published. The first" \
            "submissions of an account can take hours or days, so run the workflow again later." >&2
        exit 1
        ;;
    *)
        echo "::error::Notarization failed: $status" >&2
        xcrun notarytool log "$id" "${credentials[@]}" >&2 || true
        exit 1
        ;;
esac
