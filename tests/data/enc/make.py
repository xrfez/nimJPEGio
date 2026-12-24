"""Writes reference.txt and progressive.txt: what libjpeg (through Pillow) writes for pictures made
from formulas, baseline and with its default progressive scan script.

One line for each case: `width height mode kind quality subsampling huffman restart length digest`,
where digest is FNV-1a 64 of the whole file; in progressive.txt the huffman word is `progressive`
(libjpeg then always makes its tables from the picture). The pictures are made by `picture` below, and in the
same way by the test that reads the file. Needs Pillow 13 with libjpeg-turbo; run it from anywhere.
"""
import io
import os

from PIL import Image, ImageFile

ImageFile.MAXBLOCK = 1 << 22  # Pillow's own output buffer is too small for some pictures


def picture(w, h, kind, channels):
    """Interleaved samples from integer formulas."""
    out = bytearray()
    state = w * 1000 + h
    for y in range(h):
        for x in range(w):
            for c in range(channels):
                if kind == "noise":
                    state = (state * 1103515245 + 12345) & 0x7FFFFFFF
                    v = (state >> 16) & 255
                elif kind == "smooth":
                    v = [x * 255 // max(1, w - 1), y * 255 // max(1, h - 1),
                         (x + y) * 255 // max(1, w + h - 2), 255 - x * 255 // max(1, w - 1)][c]
                elif kind == "edges":
                    v = 255 if (x // 3 + y // 5) & 1 else c * 60
                else:  # flat
                    v = [200, 30, 90, 140][c]
                out.append(v)
    return bytes(out)


def fnv(data):
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def encode(w, h, mode, kind, q, sub, huff, restart):
    # storedrgb: RGB kept as it is. cmyk: ink amounts; Pillow stores 255 - ink, with an Adobe segment.
    model, channels = {"grey": ("L", 1), "rgb": ("RGB", 3), "storedrgb": ("RGB", 3), "cmyk": ("CMYK", 4)}[mode]
    im = Image.frombytes(model, (w, h), picture(w, h, kind, channels))
    kw = dict(quality=q, optimize=huff == "optimised", progressive=huff == "progressive")
    if mode == "rgb":
        kw["subsampling"] = {"444": 0, "422": 1, "420": 2}[sub]
    if mode == "storedrgb":
        kw["keep_rgb"] = True
    if restart:
        kw["restart_marker_blocks"] = restart
    b = io.BytesIO()
    im.save(b, "JPEG", **kw)
    return b.getvalue()


def cases():
    sizes = [(1, 1), (7, 5), (8, 8), (16, 16), (17, 9), (15, 30), (33, 31), (64, 48), (50, 40), (40, 24), (97, 58)]
    n = 0
    for w, h in sizes:
        for mode, subs in (("grey", ("444",)), ("rgb", ("420", "422", "444"))):
            for kind in ("noise", "smooth", "edges", "flat"):
                for sub in subs:
                    for huff in ("standard", "optimised"):
                        yield w, h, mode, kind, (1, 30, 50, 75, 90, 95, 100)[n % 7], sub, huff, (0, 0, 1, 0, 5)[n % 5]
                        n += 1
    for w, h in sizes:
        for mode in ("storedrgb", "cmyk"):
            for kind in ("noise", "smooth", "edges", "flat"):
                for huff in ("standard", "optimised"):
                    yield w, h, mode, kind, (1, 30, 50, 75, 90, 95, 100)[n % 7], "444", huff, (0, 0, 1, 0, 5)[n % 5]
                    n += 1


def progressive_cases():
    n = 0
    for w, h in [(1, 1), (7, 5), (8, 8), (16, 16), (17, 9), (15, 30), (33, 31), (64, 48), (97, 58), (200, 150)]:
        for mode, subs in (("grey", ("444",)), ("rgb", ("420", "422", "444")), ("storedrgb", ("444",)), ("cmyk", ("444",))):
            for kind in ("noise", "smooth", "edges", "flat"):
                for sub in subs:
                    yield w, h, mode, kind, (1, 30, 50, 75, 90, 95, 100)[n % 7], sub, "progressive", (0, 0, 1, 0, 5)[n % 5]
                    n += 1


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    for name, chosen in (("reference.txt", cases()), ("progressive.txt", progressive_cases())):
        with open(os.path.join(here, name), "w", newline="\n") as f:
            for case in chosen:
                data = encode(*case)
                f.write(" ".join(map(str, case)) + " %d %016x\n" % (len(data), fnv(data)))
