"""Stands in for the Adobe DNG Converter. The "raw files" of the tests already are uncompressed DNGs."""

import shutil
import sys
from pathlib import Path

args = sys.argv[1:]
source = Path(args[-1])
target = Path(args[args.index("-d") + 1]) / args[args.index("-o") + 1]
if target.exists():
    sys.exit("the converter must never be asked to overwrite a file")
# Like the original: no output file and exit code 0 for unreadable input.
if source.read_bytes()[:4] == b"II*\0":
    shutil.copyfile(source, target)
