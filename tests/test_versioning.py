import os
import shutil
import subprocess
import sys
import zipfile

import pytest
from conftest import ROOT

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="releases are built on macOS")


@pytest.fixture
def repo(tmp_path):
    """A copy of the project as a fresh git repository without tags."""
    for name in ("scripts", "helper", "NegativeInverter.lrplugin"):
        shutil.copytree(ROOT / name, tmp_path / name, ignore=shutil.ignore_patterns("neginvert"))
    windows_helper = tmp_path / "NegativeInverter.lrplugin" / "bin" / "neginvert.exe"
    windows_helper.parent.mkdir(exist_ok=True)
    windows_helper.write_bytes(b"built by another job")
    shutil.copy(ROOT / "LICENSE", tmp_path)
    git(tmp_path, "init", "-q")
    git(
        tmp_path, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x", "--allow-empty"
    )
    return tmp_path


def git(repo, *args):
    subprocess.run(["git", *args], cwd=repo, check=True)


def script(repo, name, *args, **env):
    base = {k: v for k, v in os.environ.items() if k not in ("GITHUB_ACTIONS", "RELEASE_VERSION")}
    command = [repo / "scripts" / name, *args]
    return subprocess.run(command, cwd=repo, env=base | env, capture_output=True, text=True)


@pytest.mark.parametrize(
    ("tags", "bump", "expected"),
    [
        ([], "PATCH", "0.0.1"),
        ([], "MAJOR", "1.0.0"),
        (["v1.2.3"], "PATCH", "1.2.4"),
        (["v1.2.3"], "MINOR", "1.3.0"),
        (["v1.2.3"], "MAJOR", "2.0.0"),
        (["v1.9.0", "v1.10.0", "v1.2.0"], "PATCH", "1.10.1"),  # numeric, not alphabetical
        (["v1.0.0", "v2.0.0-beta", "vacation", "9.9.9"], "MINOR", "1.1.0"),  # only vX.Y.Z counts
    ],
)
def test_next_version(repo, tags, bump, expected):
    for tag in tags:
        git(repo, "tag", tag)
    assert script(repo, "next-version.sh", bump).stdout.strip() == expected


def test_next_version_rejects_unknown_bump(repo):
    assert script(repo, "next-version.sh", "patch").returncode == 2


@pytest.mark.skipif(sys.platform != "darwin", reason="the helper program is built for macOS")
@pytest.mark.parametrize(
    ("env", "version"),
    [
        ({}, "1.4.2-DEV"),
        ({"RELEASE_VERSION": "1.5.0"}, "1.4.2-DEV"),  # not possible outside of GitHub Actions
        ({"GITHUB_ACTIONS": "true"}, "1.4.2-DEV"),  # pull requests
        ({"GITHUB_ACTIONS": "true", "RELEASE_VERSION": "1.5.0"}, "1.5.0"),
    ],
    ids=["local", "local-with-version", "ci", "release"],
)
def test_package(repo, env, version):
    git(repo, "tag", "v1.4.2")
    result = script(repo, "package.sh", **env)
    assert result.returncode == 0, result.stderr
    assert [p.name for p in (repo / "dist").iterdir()] == [f"NegativeInverter-{version}.zip"]
    with zipfile.ZipFile(repo / "dist" / f"NegativeInverter-{version}.zip") as package:
        info = package.read("NegativeInverter.lrplugin/Info.lua").decode()
        helper = package.getinfo("NegativeInverter.lrplugin/bin/neginvert")
        assert "NegativeInverter.lrplugin/LICENSE.txt" in package.namelist()
        assert "NegativeInverter.lrplugin/bin/neginvert.exe" in package.namelist()
    major, minor, patch = version.removesuffix("-DEV").split(".")
    expected = f'major = {major}, minor = {minor}, revision = {patch}, display = "{version}"'
    assert expected in info
    assert helper.external_attr >> 16 & 0o111, "helper must stay executable"


def test_package_rejects_invalid_version(repo):
    result = script(repo, "package.sh", GITHUB_ACTIONS="true", RELEASE_VERSION="1.5")
    assert result.returncode == 1 and "Invalid version" in result.stderr


@pytest.mark.skipif(sys.platform != "darwin", reason="the helper program is built for macOS")
@pytest.mark.skipif(shutil.which("x86_64-w64-mingw32-gcc") is not None, reason="builds the missing program")
def test_release_requires_windows_helper(repo):
    (repo / "NegativeInverter.lrplugin" / "bin" / "neginvert.exe").unlink()
    result = script(repo, "package.sh", GITHUB_ACTIONS="true", RELEASE_VERSION="1.5.0")
    assert result.returncode == 1 and "Windows helper program is missing" in result.stderr
    assert script(repo, "package.sh").returncode == 0
