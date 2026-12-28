#!/usr/bin/env bash
# Cross-compiles the helper program for Windows into the plug-in folder. Needs MinGW-w64:
# "brew install mingw-w64" or "apt-get install gcc-mingw-w64-x86-64".
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p NegativeInverter.lrplugin/bin
x86_64-w64-mingw32-gcc -O2 -Wall -Wextra -Werror -static -s \
    -o NegativeInverter.lrplugin/bin/neginvert.exe helper/neginvert.c -lshell32
echo "Built NegativeInverter.lrplugin/bin/neginvert.exe"
