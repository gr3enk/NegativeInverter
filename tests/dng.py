"""Writes and reads minimal uncompressed DNG files, laid out like those of the Adobe DNG Converter."""

import struct

import numpy as np

BYTE, ASCII, SHORT, LONG, RATIONAL, SRATIONAL = 1, 2, 3, 4, 5, 10
UNDEFINED, FLOAT, DOUBLE = 7, 11, 12
FORMATS = {BYTE: "B", ASCII: "c", SHORT: "H", LONG: "I", RATIONAL: "II", SRATIONAL: "ii"}
FORMATS |= {UNDEFINED: "B", FLOAT: "f", DOUBLE: "d"}
BLACK, WHITE = 1008, 15520


def _ifd(blob, entries):
    """Appends an IFD and its values to blob and returns the IFD offset."""
    records = []
    for tag, (kind, values) in sorted(entries.items()):
        if kind == ASCII:
            data = values.encode() + b"\0"
            count = len(data)
        elif kind in (RATIONAL, SRATIONAL):
            data = b"".join(struct.pack("<" + FORMATS[kind], round(v * 10000), 10000) for v in values)
            count = len(values)
        else:
            data = struct.pack(f"<{len(values)}{FORMATS[kind]}", *values)
            count = len(values)
        if len(data) <= 4:
            value = data.ljust(4, b"\0")
        else:
            blob.extend(b"\0" * (len(blob) % 2))
            value = struct.pack("<I", len(blob))
            blob.extend(data)
        records.append(struct.pack("<HHI", tag, kind, count) + value)
    blob.extend(b"\0" * (len(blob) % 2))
    offset = len(blob)
    blob.extend(struct.pack("<H", len(records)) + b"".join(records) + b"\0" * 4)
    return offset


def write(path, pixels, compression=1):
    """pixels: (h, w) for a Bayer mosaic (RGGB) or (h, w, 3) for linear raw data, uint16."""
    height, width = pixels.shape[:2]
    linear = pixels.ndim == 3
    blob = bytearray(b"II*\0\0\0\0\0")
    strip = len(blob)
    blob.extend(pixels.astype("<u2").tobytes())
    samples = 3 if linear else 1
    raw = {
        254: (LONG, [0]),
        256: (LONG, [width]),
        257: (LONG, [height]),
        258: (SHORT, [16] * samples),
        259: (SHORT, [compression]),
        262: (SHORT, [34892 if linear else 32803]),
        273: (LONG, [strip]),
        277: (SHORT, [samples]),
        278: (LONG, [height]),
        279: (LONG, [pixels.size * 2]),
        284: (SHORT, [1]),
        50714: (SHORT, [BLACK] * samples),
        50717: (SHORT, [WHITE] * samples),
        50719: (LONG, [0, 0]),
        50720: (LONG, [width, height]),
    }
    if not linear:
        raw |= {33421: (SHORT, [2, 2]), 33422: (BYTE, [0, 1, 1, 2])}
    sub = _ifd(blob, raw)
    root = {
        254: (LONG, [1]),
        262: (SHORT, [2]),
        271: (ASCII, "Test"),
        272: (ASCII, "Test Camera"),
        274: (SHORT, [1]),
        330: (LONG, [sub]),
        700: (BYTE, list(b"<old develop settings/>")),
        50708: (ASCII, "Test Camera"),
        50721: (SRATIONAL, [1, 0, 0, 0, 1, 0, 0, 0, 1]),
        50728: (RATIONAL, [0.6, 1, 0.7]),
        50936: (ASCII, "Adobe Standard"),
        51111: (BYTE, [0] * 16),
    }
    struct.pack_into("<I", blob, 4, _ifd(blob, root))
    with open(path, "wb") as file:
        file.write(blob)
    return str(path)


def _read_ifd(blob, offset):
    tags = {}
    for i in range(struct.unpack_from("<H", blob, offset)[0]):
        at = offset + 2 + 12 * i
        tag, kind, count = struct.unpack_from("<HHI", blob, at)
        fmt = "<" + FORMATS[kind] * count
        at = at + 8 if struct.calcsize(fmt) <= 4 else struct.unpack_from("<I", blob, at + 8)[0]
        values = struct.unpack_from(fmt, blob, at)
        if kind == ASCII:
            tags[tag] = b"".join(values)[:-1].decode()
        elif kind in (RATIONAL, SRATIONAL):
            tags[tag] = [a / b for a, b in zip(values[::2], values[1::2], strict=True)]
        else:
            tags[tag] = list(values)
    return tags


def read_tags(path):
    """Returns the root tags of any DNG."""
    with open(path, "rb") as file:
        blob = file.read()
    return _read_ifd(blob, struct.unpack_from("<I", blob, 4)[0])


def read(path):
    """Returns (root tags, raw image tags, pixels) of an uncompressed DNG."""
    root = read_tags(path)
    with open(path, "rb") as file:
        blob = file.read()
    raw = _read_ifd(blob, root[330][0])
    shape = (raw[257][0], raw[256][0]) + ((3,) if raw[277][0] == 3 else ())
    pixels = np.frombuffer(blob, "<u2", int(np.prod(shape)), raw[273][0]).reshape(shape)
    return root, raw, pixels


BASE = np.array([0.50, 0.35, 0.18])  # orange mask
GAMMA = np.array([0.52, 0.60, 0.66])  # contrast of the dye layers


def negative(scene, linear=False):
    """Photographs a gray scene (h, w, linear light, 0 = black) on color negative film and scans it."""
    transmission = BASE * (1 + scene[..., None]) ** -GAMMA
    rgb = np.round(BLACK + transmission * (WHITE - BLACK)).astype(np.uint16)
    return rgb if linear else mosaic(rgb)


def mosaic(rgb):
    out = rgb[..., 1].copy()
    out[::2, ::2] = rgb[::2, ::2, 0]
    out[1::2, 1::2] = rgb[1::2, 1::2, 2]
    return out


def gray_scene(height=480, width=640):
    """Smooth light distribution from film black to 60x, constant within each 2x2 mosaic cell."""
    y, x = np.mgrid[0 : height // 2, 0 : width // 2]
    wave = (np.sin(x / 23) * np.cos(y / 17) + 1) / 2
    return np.kron(60 * wave**3, np.ones((2, 2)))
