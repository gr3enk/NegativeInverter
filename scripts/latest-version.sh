#!/usr/bin/env bash
# Prints the highest released version (MAJOR.MINOR.PATCH) from the git tags, or 0.0.0.
set -euo pipefail

latest=$(git tag --list 'v*' 2>/dev/null | sed -nE 's/^v([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' \
    | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 || true)
echo "${latest:-0.0.0}"
