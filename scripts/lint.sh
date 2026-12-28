#!/usr/bin/env bash
# Runs all linters. Needs: pip install -r requirements-dev.txt, and luacheck for the Lua code.
set -euo pipefail
cd "$(dirname "$0")/.."

ruff check .
ruff format --check .
shellcheck scripts/*.sh
actionlint
cc -std=c11 -Wall -Wextra -Wshadow -Wpedantic -Werror -fsyntax-only helper/neginvert.c
if command -v luacheck > /dev/null; then
    luacheck NegativeInverter.lrplugin tests
elif [[ "${CI:-}" == "true" ]]; then
    echo "luacheck is missing" >&2
    exit 1
else
    echo "Skipped luacheck (not installed, see docs/development.md)"
fi
echo "Lint OK"
