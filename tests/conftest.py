import os
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
os.environ.setdefault("ASAN_OPTIONS", "detect_leaks=0")  # the helper exits right after its work


@pytest.fixture(scope="session")
def helper(tmp_path_factory):
    """The helper program, compiled with memory and undefined behavior checks."""
    target = tmp_path_factory.mktemp("bin") / "neginvert"
    source = ROOT / "helper" / "neginvert.c"
    flags = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=all"]
    subprocess.run(["cc", *flags, "-o", target, source, "-lm"], check=True)
    return target
