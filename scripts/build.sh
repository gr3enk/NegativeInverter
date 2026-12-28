#!/usr/bin/env bash
# Builds the helper program for macOS (Apple Silicon and Intel) into the plug-in folder.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p NegativeInverter.lrplugin/bin
clang -O2 -Wall -Wextra -Werror -arch arm64 -arch x86_64 -mmacosx-version-min=11.0 \
    -o NegativeInverter.lrplugin/bin/neginvert helper/neginvert.c
echo "Built NegativeInverter.lrplugin/bin/neginvert"
