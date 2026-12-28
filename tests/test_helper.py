"""Tests of the inversion itself, using synthetic scans whose correct result is known."""

import subprocess

import dng
import numpy as np
import pytest


def run(helper, *args):
    return subprocess.run([helper, *map(str, args)], capture_output=True, text=True)


def invert(helper, tmp_path, pixels, *options):
    source = dng.write(tmp_path / "scan.dng", pixels)
    target = tmp_path / "positive.dng"
    result = run(helper, "invert", source, target, *options)
    assert result.returncode == 0, result.stderr
    return dng.read(target)


def analyze(helper, path, *options):
    result = run(helper, "analyze", path, *options)
    assert result.returncode == 0, result.stderr
    return np.array([float(v) for v in result.stdout.split(",")]).reshape(3, 3)


def channels(pixels):
    """Red, green and blue of each mosaic cell as linear light."""
    light = (pixels.astype(float) - 1024) / (65535 - 1024)
    if pixels.ndim == 3:
        return [light[::2, ::2, c] for c in range(3)]
    return [light[::2, ::2], light[::2, 1::2], light[1::2, 1::2]]


@pytest.mark.parametrize("linear", [False, True], ids=["bayer", "linear"])
def test_recovers_neutral_linear_scene(helper, tmp_path, linear):
    scene = dng.gray_scene()
    _, _, pixels = invert(helper, tmp_path, dng.negative(scene, linear))
    red, green, blue = channels(pixels)
    light = scene[::2, ::2]
    assert np.corrcoef(green.ravel(), light.ravel())[0, 1] > 0.9995
    bright = light > 3
    assert np.abs(red[bright] / green[bright] - 1).max() < 0.05
    assert np.abs(blue[bright] / green[bright] - 1).max() < 0.05


def test_keeps_headroom_in_highlights(helper, tmp_path):
    _, _, pixels = invert(helper, tmp_path, dng.negative(dng.gray_scene()))
    assert 0.3 < channels(pixels)[1].max() < 0.7


def test_measures_film_base_and_contrast(helper, tmp_path):
    path = dng.write(tmp_path / "scan.dng", dng.negative(dng.gray_scene()))
    base, gamma, _ = analyze(helper, path)
    assert base == pytest.approx(dng.BASE, rel=0.02)
    assert gamma == pytest.approx(dng.GAMMA, rel=0.03)


def test_crop_excludes_sprocket_holes_and_holder(helper, tmp_path):
    clean = dng.negative(dng.gray_scene())
    dirty = clean.copy()
    dirty[:40] = dng.WHITE  # light source shining through the sprocket holes
    dirty[-40:] = dng.BLACK  # film holder
    area = ("--crop", 0.1, 0.1, 0.9, 0.9)
    expected = analyze(helper, dng.write(tmp_path / "clean.dng", clean), *area)
    path = dng.write(tmp_path / "dirty.dng", dirty)
    assert analyze(helper, path, *area) == pytest.approx(expected)
    assert analyze(helper, path, "--crop", 0, 0, 1, 1) != pytest.approx(expected, rel=0.1)


def test_black_and_white_uses_one_contrast(helper, tmp_path):
    path = dng.write(tmp_path / "scan.dng", dng.negative(dng.gray_scene()))
    _, gamma, _ = analyze(helper, path, "--bw")
    assert len(set(gamma)) == 1


def test_preset_color_replaces_measurement(helper, tmp_path):
    pixels = dng.negative(dng.gray_scene())
    path = dng.write(tmp_path / "scan.dng", pixels)
    measured = run(helper, "analyze", path).stdout.strip()
    _, _, automatic = invert(helper, tmp_path, pixels)
    _, _, preset = invert(helper, tmp_path, pixels, "--color", measured)
    assert np.abs(automatic.astype(int) - preset).max() <= 32  # rounding of the printed values
    _, _, other = invert(helper, tmp_path, pixels, "--color", "0.5,0.35,0.18,0.6,0.6,0.6,2,1,1")
    assert np.abs(automatic.astype(int) - other).max() > 1000


def test_describes_result_as_neutral_raw_file(helper, tmp_path):
    root, raw, _ = invert(helper, tmp_path, dng.negative(dng.gray_scene()), "--orientation", 8)
    assert root[272] == "Test Camera"
    assert root[274] == [8]
    assert root[50728] == [1, 1, 1]
    assert root[50936] == "Negative Inverter"
    assert not {700, 51111} & root.keys()  # old develop settings and checksum
    assert raw[50714] == [1024] and raw[50717] == [65535]


def test_rejects_unusable_input(helper, tmp_path):
    pixels = dng.negative(dng.gray_scene())
    compressed = dng.write(tmp_path / "compressed.dng", pixels, compression=7)
    junk = tmp_path / "junk.dng"
    junk.write_bytes(b"this is not a DNG file")
    whole = dng.write(tmp_path / "whole.dng", pixels)
    truncated = tmp_path / "truncated.dng"
    truncated.write_bytes((tmp_path / "whole.dng").read_bytes()[:5000])
    for args, message in [
        ((compressed,), "DNG is compressed"),
        ((junk,), "Not a supported DNG"),
        ((truncated,), "Damaged DNG file"),
        ((tmp_path / "missing.dng",), "Cannot open"),
        ((whole, "--crop", 0.5, 0, 0.5, 1), "Invalid analysis area"),
        ((whole, "--color", "1,2,3"), "Invalid color parameters"),
        ((whole, "--unknown"), "Unknown option"),
    ]:
        result = run(helper, "analyze", *args)
        assert result.returncode == 1 and message in result.stderr, (args, result.stderr)
