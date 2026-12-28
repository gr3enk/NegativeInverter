"""Runs the plug-in's Lua code against a fake Lightroom SDK, with the real helper program.

By default the Adobe DNG Converter is faked as well. To use the real one with real scans, set
NEGINVERT_RAW_FILES to one or more raw files, separated by colons (Windows: semicolons)."""

import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

import dng
import pytest
from conftest import ROOT
from lupa import lua51

WINDOWS = sys.platform == "win32"
CONVERTER = (
    r"C:\Program Files\Adobe\Adobe DNG Converter\Adobe DNG Converter.exe"
    if WINDOWS
    else "/Applications/Adobe DNG Converter.app/Contents/MacOS/Adobe DNG Converter"
)
FAKE_CONVERTER = [sys.executable, str(Path(__file__).with_name("fake_dng_converter.py"))]
RAW_FILES = [p for p in os.environ.get("NEGINVERT_RAW_FILES", "").split(os.pathsep) if p]


class Lightroom:
    def __init__(self, tmp_path, helper, real_converter):
        self.plugin = tmp_path / "NegativeInverter.lrplugin"
        shutil.copytree(ROOT / "NegativeInverter.lrplugin", self.plugin, ignore=shutil.ignore_patterns("bin"))
        (self.plugin / "bin").mkdir()
        shutil.copy(helper, self.plugin / "bin")
        self.temp = tmp_path / "temp dir"
        self.folder = tmp_path / "Anna's Negätive & Dias 100%"  # quoting must survive this
        self.folder.mkdir()
        self.converter_installed = True

        def exists(path):
            if path == CONVERTER and not real_converter:
                return self.converter_installed
            return os.path.exists(path)

        def execute(command):
            if WINDOWS:
                if not real_converter:
                    fake = subprocess.list2cmdline(f"{arg}" for arg in FAKE_CONVERTER)
                    command = command.replace(f'"{CONVERTER}"', fake)
                return subprocess.run(f"cmd.exe /c {command}").returncode  # like Lightroom does
            if not real_converter:
                command = command.replace(shlex.quote(CONVERTER), shlex.join(FAKE_CONVERTER))
            return subprocess.run(command, shell=True).returncode

        def delete(path):
            if os.path.isdir(path):
                shutil.rmtree(path)
            elif os.path.exists(path):
                os.remove(path)

        self.lua = lua51.LuaRuntime()
        self.lua.globals().HOST = self.table(
            plugin=str(self.plugin),
            temp=str(self.temp),
            exists=exists,
            execute=execute,
            delete=delete,
            read=lambda path: Path(path).read_text(encoding="utf-8"),
            separator=os.sep,
            windows=WINDOWS,
            mkdirs=lambda path: os.makedirs(path, exist_ok=True),
        )
        self.lua.execute(Path(__file__).with_name("lightroom_sdk.lua").read_text(encoding="utf-8"))
        self.sdk = self.lua.globals().SDK

    def table(self, **values):
        return self.lua.table_from(values)

    def photo(self, path, file_format="RAW", develop=None, **metadata):
        return self.sdk.photo(str(path), file_format, self.table(**(develop or {})), self.table(**metadata))

    def run(self, script, photos, **prefs):
        self.sdk.reset()
        self.sdk.target = self.lua.table_from(photos)
        self.sdk.prefs = self.table(**prefs)
        self.lua.globals().dofile(str(self.plugin / script))
        return list(self.sdk.added.values()), list(self.sdk.messages.values())


def make_lightroom(tmp_path, helper, real):
    lightroom = Lightroom(tmp_path, helper, real)
    if real:
        lightroom.files = [Path(shutil.copy(f, lightroom.folder)) for f in RAW_FILES]
    else:
        pixels = dng.negative(dng.gray_scene())
        lightroom.files = [Path(dng.write(lightroom.folder / f"scan{i}.NEF", pixels)) for i in (1, 2)]
    return lightroom


@pytest.fixture
def lightroom(tmp_path, helper):
    return make_lightroom(tmp_path, helper, real=False)


@pytest.fixture(params=["fake", "real"])
def any_lightroom(request, tmp_path, helper):
    if request.param == "real" and not RAW_FILES:
        pytest.skip("NEGINVERT_RAW_FILES is not set")
    return make_lightroom(tmp_path, helper, request.param == "real")


CROP = {"CropLeft": 0.1, "CropTop": 0.12, "CropRight": 0.9, "CropBottom": 0.88, "CropAngle": 1.5}


def test_single_photo(any_lightroom):
    lr = any_lightroom
    develop = {**CROP, "orientation": "DA", "Exposure2012": 2}
    keywords = lr.lua.table_from(["Film"])
    source = lr.photo(lr.files[0], develop=develop, rating=3, title="Café", keywords=keywords)
    (positive,), messages = lr.run("InvertWithDialog.lua", [source])

    assert messages == []
    assert positive.path == str(lr.files[0].with_suffix("")) + "-positive.dng"
    assert positive.stackedWith is not None
    assert dict(positive.applied) == CROP  # and no other develop settings
    assert dict(positive.written) == {"rating": 3, "title": "Café"}
    assert list(positive.keywords.values()) == ["Film"]
    assert lr.sdk.module == "develop"
    assert lr.sdk.activeFolder == str(lr.folder)
    assert dng.read_tags(positive.path)[274] == [8]
    assert os.listdir(lr.temp) == []


def test_roll_in_black_and_white(any_lightroom):
    lr = any_lightroom
    photos = [lr.photo(f) for f in lr.files]
    options = {"balance": "roll", "film": "bw", "openDevelop": False}
    added, messages = lr.run("InvertDirect.lua", photos, **options)
    assert messages == []
    assert len(added) == len(photos) == lr.sdk.selected
    assert all(p.applied.ConvertToGrayscale for p in added)
    assert lr.sdk.module is None
    if len(photos) > 1:
        assert len(lr.sdk.steps) == 2 * len(photos)  # analysis pass and inversion pass


def test_never_overwrites_existing_positives(lightroom):
    names = []
    for _ in range(3):
        (positive,), _ = lightroom.run("InvertDirect.lua", [lightroom.photo(lightroom.files[0])])
        names.append(Path(positive.path).name)
    assert names == ["scan1-positive.dng", "scan1-positive-2.dng", "scan1-positive-3.dng"]


def test_skips_unsuitable_files(lightroom):
    photos = [lightroom.photo(lightroom.folder / "photo.JPG", "JPG")]
    photos.append(lightroom.photo(lightroom.folder / "missing.NEF"))
    done = ["a-positive.dng", "a-positive-2.dng", "a-Positive.dng", "a-Positiv.dng", "a-Positiv-2.dng"]
    photos += [lightroom.photo(lightroom.folder / name, "DNG") for name in done]
    added, (message,) = lightroom.run("InvertDirect.lua", photos)
    assert added == []
    assert "photo.JPG: not a raw file" in message
    assert "missing.NEF: original file not found" in message
    assert message.count("is already a positive") == len(done)


def test_damaged_file_does_not_stop_the_batch(lightroom):
    damaged = lightroom.folder / "damaged.NEF"
    damaged.write_bytes(b"junk")
    photos = [lightroom.photo(damaged), lightroom.photo(lightroom.files[0])]
    added, (message,) = lightroom.run("InvertDirect.lua", photos)
    assert len(added) == 1
    assert message.startswith("1 inverted, 1 with problems") and "damaged.NEF" in message


def test_reports_the_reason_given_by_the_helper(lightroom):
    tiny = Path(dng.write(lightroom.folder / "tiny.NEF", dng.negative(dng.gray_scene(20, 20))))
    _, (message,) = lightroom.run("InvertDirect.lua", [lightroom.photo(tiny)])
    assert message.endswith("tiny.NEF: Inversion failed: Analysis area is too small")


def test_adds_photo_without_stack_if_stacking_fails(lightroom):
    photo = lightroom.photo(lightroom.files[0], failStack=True)
    (positive,), messages = lightroom.run("InvertDirect.lua", [photo])
    assert positive.stackedWith is None and messages == []


def test_canceled_dialog_changes_nothing(lightroom):
    lightroom.sdk.answer = "cancel"
    added, messages = lightroom.run("InvertWithDialog.lua", [lightroom.photo(lightroom.files[0])])
    assert added == messages == []


def test_missing_converter_is_reported(lightroom):
    lightroom.converter_installed = False
    added, messages = lightroom.run("InvertDirect.lua", [lightroom.photo(lightroom.files[0])])
    assert added == [] and "Adobe DNG Converter is missing" in messages[0]


def test_single_photo_keeps_roll_preference(lightroom):
    lightroom.run("InvertWithDialog.lua", [lightroom.photo(lightroom.files[0])], balance="roll")
    assert lightroom.sdk.prefs.balance == "roll"


def test_dialog_has_only_one_radio_group(lightroom):
    # macOS treats all radio buttons of the dialog as one group.
    lightroom.run("InvertWithDialog.lua", [lightroom.photo(lightroom.files[0])])
    assert list(lightroom.sdk.radio) == ["film"]


def test_plugin_info(lightroom):
    info = lightroom.lua.globals().dofile(str(lightroom.plugin / "Info.lua"))
    for menu in (info.LrExportMenuItems, info.LrLibraryMenuItems):
        items = list(menu.values())
        assert items[0].title == "Invert Negative"  # the keyboard shortcut depends on this title
        assert all((lightroom.plugin / item.file).exists() for item in items)
    assert info.VERSION.display == "0.0.0-DEV"
