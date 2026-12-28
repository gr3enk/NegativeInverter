#!/usr/bin/env bash
# Imports the Developer ID certificate into a temporary keychain and prints its signing identity.
# Only meant for GitHub Actions, because it changes the keychain search list.
#
# Needs APPLE_CERTIFICATE_P12 (base64) and APPLE_CERTIFICATE_PASSWORD.
set -euo pipefail

if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
    echo "This script only runs in GitHub Actions" >&2
    exit 1
fi

keychain=$RUNNER_TEMP/signing.keychain-db
certificate=$RUNNER_TEMP/certificate.p12
password=$(uuidgen)
trap 'rm -f "$certificate"' EXIT
base64 --decode <<< "$APPLE_CERTIFICATE_P12" > "$certificate"

{
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings -lut 3600 "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$certificate" -k "$keychain" -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain"
    security list-keychains -d user -s "$keychain" login.keychain-db
} > /dev/null

identity=$(security find-identity -v -p codesigning "$keychain" \
    | awk '/"Developer ID Application:/ { print $2; exit }')
if [[ -z "$identity" ]]; then
    echo "APPLE_CERTIFICATE_P12 contains no valid \"Developer ID Application\" certificate" >&2
    exit 1
fi
echo "$identity"
