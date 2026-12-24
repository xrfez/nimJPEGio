"""Writes ycck.txt: what libjpeg-turbo writes for four-channel pictures made from formulas (`picture` in
make.py). It stores them as YCCK and takes the samples as they are to be stored, so they equal this
library's with `inverted: jiNo`. Tables of Annex K, no restarts, accurate integer transform.

4:2:0 comes from imagecodecs, which calls libjpeg itself but writes YCCK in no other subsampling. 4:2:2 and
4:4:4 come from simplejpeg (TurboJPEG), which takes the fast transform below quality 96 whatever `fastdct`
says: they start at 96. From 96 on both must write the same 4:2:0 file, which is checked here.

One line for each case: `width height ycck kind quality subsampling standard restart length digest`, as in
reference.txt. Needs imagecodecs, simplejpeg and numpy; run it from anywhere.
"""
import os

import imagecodecs
import numpy
import simplejpeg

from make import fnv, picture

SIZES = [(1, 1), (7, 5), (8, 8), (16, 16), (17, 9), (15, 30), (33, 31), (64, 48), (50, 40), (40, 24), (97, 58)]


def by_libjpeg(pixels, q):
    return bytes(
        imagecodecs.jpeg8_encode(
            pixels, q, colorspace="CMYK", outcolorspace="YCCK", subsampling="420", optimize=False
        )
    )


def by_turbojpeg(pixels, q, sub):
    assert q >= 96
    return simplejpeg.encode_jpeg(pixels, q, "CMYK", sub, fastdct=False)


def main():
    n = 0
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ycck.txt")
    with open(path, "w", newline="\n") as f:
        for w, h in SIZES:
            for kind in ("noise", "smooth", "edges", "flat"):
                pixels = numpy.frombuffer(picture(w, h, kind, 4), numpy.uint8).reshape(h, w, 4).copy()
                for sub in ("420", "422", "444"):
                    if sub == "420":
                        q = (1, 30, 50, 75, 90, 95, 100)[n % 7]
                        data = by_libjpeg(pixels, q)
                        assert by_libjpeg(pixels, 97) == by_turbojpeg(pixels, 97, sub)
                    else:
                        q = (96, 97, 98, 99, 100)[n % 5]
                        data = by_turbojpeg(pixels, q, sub)
                    n += 1
                    f.write(f"{w} {h} ycck {kind} {q} {sub} standard 0 {len(data)} {fnv(data):016x}\n")


if __name__ == "__main__":
    main()
