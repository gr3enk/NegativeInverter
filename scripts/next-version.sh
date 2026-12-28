#!/usr/bin/env bash
# Prints the version that follows the latest release. Usage: next-version.sh MAJOR|MINOR|PATCH
set -euo pipefail

IFS=. read -r major minor patch <<< "$("$(dirname "$0")/latest-version.sh")"
case "${1:-}" in
    MAJOR) echo "$((major + 1)).0.0" ;;
    MINOR) echo "$major.$((minor + 1)).0" ;;
    PATCH) echo "$major.$minor.$((patch + 1))" ;;
    *) echo "Usage: $0 MAJOR|MINOR|PATCH" >&2; exit 2 ;;
esac
