"""Writes ycck.txt: what libjpeg-turbo's TurboJPEG interface writes for four-channel pictures made from
formulas (`picture` in make.py). It stores them as YCCK and takes the samples as they are to be stored,
so they equal this library's with `inverted: jiNo`. Tables of Annex K, no restarts, accurate transform.

One line for each case: `width height ycck kind quality subsampling standard restart length digest`, as in
reference.txt. Needs simplejpeg and numpy; run it from anywhere.
"""
import os

import numpy
import simplejpeg

from make import fnv, picture

SIZES = [(1, 1), (7, 5), (8, 8), (16, 16), (17, 9), (15, 30), (33, 31), (64, 48), (50, 40), (40, 24), (97, 58)]


def main():
    n = 0
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ycck.txt")
    with open(path, "w", newline="\n") as f:
        for w, h in SIZES:
            for kind in ("noise", "smooth", "edges", "flat"):
                for sub in ("420", "422", "444"):
                    q = (1, 30, 50, 75, 90, 95, 100)[n % 7]
                    n += 1
                    pixels = numpy.frombuffer(picture(w, h, kind, 4), numpy.uint8).reshape(h, w, 4).copy()
                    data = simplejpeg.encode_jpeg(pixels, q, "CMYK", sub, fastdct=False)
                    f.write(f"{w} {h} ycck {kind} {q} {sub} standard 0 {len(data)} {fnv(data):016x}\n")


if __name__ == "__main__":
    main()
