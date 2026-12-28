#!/usr/bin/env bash
# Builds dist/NegativeInverter-<version>.zip.
#
# Only the release workflow produces official version numbers. Every other build is based on the
# latest release and always carries the suffix -DEV.
#
# If CODESIGN_IDENTITY is set, the helper program is signed with it, as required for notarization.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${GITHUB_ACTIONS:-}" == "true" && -n "${RELEASE_VERSION:-}" ]]; then
    version=$RELEASE_VERSION
    display=$version
else
    version=$(scripts/latest-version.sh)
    display=$version-DEV
fi
if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "Invalid version: $version (expected MAJOR.MINOR.PATCH)" >&2
    exit 1
fi
stamp="VERSION = { major = ${BASH_REMATCH[1]}, minor = ${BASH_REMATCH[2]}, revision = ${BASH_REMATCH[3]}, display = \"$display\" },"

scripts/build.sh
if command -v x86_64-w64-mingw32-gcc > /dev/null; then
    scripts/build-windows.sh
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
plugin=$stage/NegativeInverter.lrplugin
mkdir -p "$plugin/bin" dist
cp NegativeInverter.lrplugin/*.lua "$plugin/"
cp NegativeInverter.lrplugin/bin/neginvert "$plugin/bin/"
if [[ -f NegativeInverter.lrplugin/bin/neginvert.exe ]]; then
    cp NegativeInverter.lrplugin/bin/neginvert.exe "$plugin/bin/"
elif [[ "$display" == "$version" ]]; then
    echo "The Windows helper program is missing, a release must contain it" >&2
    exit 1
else
    echo "Note: this package has no Windows support, MinGW-w64 is not installed"
fi
cp LICENSE "$plugin/LICENSE.txt"
sed -E -e '/^ *-- Placeholder for local use\./d' -e "s/^( *)VERSION = .*/\1$stamp/" \
    NegativeInverter.lrplugin/Info.lua > "$plugin/Info.lua"
grep -qF "$stamp" "$plugin/Info.lua" || { echo "Could not set the version in Info.lua" >&2; exit 1; }

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$CODESIGN_IDENTITY" --identifier local.negativeinverter.helper \
        --options runtime --timestamp "$plugin/bin/neginvert"
    codesign --verify --strict "$plugin/bin/neginvert"
fi

zip=$PWD/dist/NegativeInverter-$display.zip
rm -f "$zip"
(cd "$stage" && zip -qrX "$zip" NegativeInverter.lrplugin)
echo "Packaged dist/NegativeInverter-$display.zip"
