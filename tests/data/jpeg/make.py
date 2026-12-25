#!/usr/bin/env python3
"""Writes the synthetic JPEG fixtures of tests/tjpegread*.nim and what they must decode to.

Run it from anywhere: `python3 tests/data/jpeg/make.py` (Pillow 13 needed). Every image is
made here from formulas and a fixed random seed: no photographs, no private data.

Per fixture NAME it writes
  NAME.jpg     the stream
  NAME.stored  the samples as libjpeg (through Pillow) gives them without colour
               conversion: grey, YCbCr (Pillow's `draft`), RGB, or CMYK/YCCK as
               stored in the file (Adobe files store 255 - ink)
  NAME.rgb     the same picture converted to RGB by Pillow (not for grey)
and one line per fixture in index.txt:
  name width height components colour(grey ycbcr rgb cmyk ycck) hasRgb(0/1) note
Streams made by the small encoder below (arbitrary sampling, non-interleaved scans, fill
bytes) are decoded by Pillow to get their expected samples, like the others.

`make.py twocomp` writes only the streams of two components, into twocomp/. It needs no
Pillow, which cannot open them: twocomp/reference.nim writes their expected samples.
"""
import io
import math
import os
import random
import struct
import sys

try:
    from PIL import Image
except ImportError:
    if sys.argv[1:] != ["twocomp"]:
        raise

HERE = os.path.dirname(os.path.abspath(__file__))
index = []


def pattern(w, h, seed, kind):
    """Synthetic picture data: a list of (r, g, b) rows."""
    rnd = random.Random(seed)
    px = []
    for y in range(h):
        row = []
        for x in range(w):
            if kind == "gradient":
                v = ((x * 255) // max(1, w - 1), (y * 255) // max(1, h - 1),
                     ((x + y) * 255) // max(1, w + h - 2))
            elif kind == "bars":
                bars = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
                        (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
                v = bars[(x * 8) // max(1, w)]
            elif kind == "noise":
                v = (rnd.randrange(256), rnd.randrange(256), rnd.randrange(256))
            else:  # mixed: gradient with a ring and some noise
                d = math.hypot(x - w / 2, y - h / 2)
                base = (x * 255 // max(1, w - 1), y * 255 // max(1, h - 1), int(127 + 120 * math.sin(d / 3)))
                v = tuple(max(0, min(255, c + rnd.randrange(-12, 13))) for c in base)
            row.append(v)
        px.append(row)
    return px


def make_image(w, h, mode, seed=1, kind="mixed"):
    px = pattern(w, h, seed, kind)
    im = Image.new("RGB", (w, h))
    im.putdata([p for row in px for p in row])
    if mode == "L":
        return im.convert("L")
    if mode == "CMYK":
        rnd = random.Random(seed + 7)
        cm = Image.new("CMYK", (w, h))
        data = []
        for y in range(h):
            for x in range(w):
                r, g, b = px[y][x]
                data.append((255 - r, 255 - g, 255 - b, min(255, (x * 3 + y * 2) % 200 + rnd.randrange(30))))
        cm.putdata(data)
        return cm
    return im


def save(name, data, stored_mode, note, colour, ncomp, rgb=True):
    """Writes NAME.jpg and the expected files; stored_mode: 'L', 'draft', 'RGB', 'CMYK'."""
    path = os.path.join(HERE, name)
    with open(path + ".jpg", "wb") as f:
        f.write(data)
    im = Image.open(io.BytesIO(data))
    w, h = im.size
    has_rgb = 0
    if stored_mode == "draft":
        im.draft("YCbCr", im.size)
        im.load()
        assert im.mode == "YCbCr", im.mode
        stored = im.tobytes()
    elif stored_mode == "CMYK":
        im.load()
        assert im.mode == "CMYK", im.mode
        stored = bytes(255 - c for c in im.tobytes())  # Pillow always undoes the Adobe inversion
    else:
        im.load()
        stored = im.tobytes()
    if stored is not None:
        with open(path + ".stored", "wb") as f:
            f.write(stored)
        if stored_mode != "L" and rgb:
            full = Image.open(io.BytesIO(data))
            full.load()
            with open(path + ".rgb", "wb") as f:
                f.write(full.convert("RGB").tobytes())
            has_rgb = 1
    index.append("%s %d %d %d %s %d %s" % (name, w, h, ncomp, colour, has_rgb, note))


def jpg(im, **kw):
    b = io.BytesIO()
    im.save(b, "JPEG", **kw)
    return b.getvalue()


def patch_adobe_transform(data, t):
    i = data.find(b"Adobe")
    assert i > 0
    return data[:i + 11] + bytes([t]) + data[i + 12:]


# ---- Pillow's encoder ------------------------------------------------------------

def pillow_set():
    for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48)]:
        g = make_image(w, h, "L", seed=w)
        save("grey_%dx%d_q75" % (w, h), jpg(g, quality=75), "L", "baseline grey", "grey", 1)
    save("grey_64x48_q30", jpg(make_image(64, 48, "L", 3, "noise"), quality=30), "L", "noise", "grey", 1)
    save("grey_64x48_opt", jpg(make_image(64, 48, "L", 4), quality=90, optimize=True), "L", "optimized tables", "grey", 1)
    for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48)]:
        for sub, nm in [(0, "444"), (1, "422"), (2, "420")]:
            im = make_image(w, h, "RGB", seed=w + h)
            save("ycc%s_%dx%d_q75" % (nm, w, h), jpg(im, quality=75, subsampling=sub), "draft",
                 "YCbCr", "ycbcr", 3)
    for q in (30, 95, 100):
        for sub, nm in [(0, "444"), (2, "420")]:
            im = make_image(64, 48, "RGB", seed=q, kind="noise" if q == 30 else "mixed")
            save("ycc%s_64x48_q%d" % (nm, q), jpg(im, quality=q, subsampling=sub), "draft", "quality %d" % q, "ycbcr", 3)
    im = make_image(33, 17, "RGB", seed=5)
    # Pillow's "4:1:1" argument writes a 4:2:0 stream (2x2 luma, 1x1 chroma); a true 4x1
    # stream is enc_h4_sampling_41x9 below
    save("ycc420_33x17_q75_arg411", jpg(im, quality=75, subsampling="4:1:1"), "draft",
         "Pillow's 4:1:1 argument (a 4:2:0 stream)", "ycbcr", 3)
    # chroma only 1 to 5 samples wide: libjpeg replicates when it is 2 or fewer wide
    for w in range(1, 6):
        for sub, nm in [(1, "422"), (2, "420")]:
            save("ycc%s_%dx19_q96" % (nm, w), jpg(make_image(w, 19, "RGB", seed=w + 40, kind="noise"),
                                                  quality=96, subsampling=sub),
                 "draft", "narrow chroma", "ycbcr", 3)
    save("ycc420_64x48_opt", jpg(make_image(64, 48, "RGB", 9, "bars"), quality=85, subsampling=2, optimize=True),
         "draft", "optimized tables, colour bars", "ycbcr", 3)
    save("ycc420_64x48_rst2", jpg(make_image(64, 48, "RGB", 11), quality=80, subsampling=2, restart_marker_blocks=2),
         "draft", "restart every 2 MCUs", "ycbcr", 3)
    save("ycc444_33x17_rstrow", jpg(make_image(33, 17, "RGB", 12), quality=80, subsampling=0, restart_marker_rows=1),
         "draft", "restart every MCU row", "ycbcr", 3)
    save("grey_64x48_rst3", jpg(make_image(64, 48, "L", 13), quality=80, restart_marker_blocks=3), "L",
         "restart every 3 blocks", "grey", 1)
    save("ycc420_17x33_q16bit", jpg(make_image(17, 33, "RGB", 14), subsampling=2,
                                    qtables=[[40 + i * 3 for i in range(64)], [60 + i * 5 for i in range(64)]]),
         "draft", "16-bit quantisation tables", "ycbcr", 3)
    save("rgb_33x17_q90", jpg(make_image(33, 17, "RGB", 15), quality=90, keep_rgb=True), "RGB",
         "RGB without colour transform", "rgb", 3)
    save("rgb_64x48_q95", jpg(make_image(64, 48, "RGB", 16, "bars"), quality=95, keep_rgb=True), "RGB",
         "RGB without colour transform", "rgb", 3)
    save("cmyk_32x24_q90", jpg(make_image(32, 24, "CMYK", 17), quality=90), "CMYK", "CMYK, Adobe inverted", "cmyk", 4)
    save("cmyk_17x9_q50", jpg(make_image(17, 9, "CMYK", 18), quality=50), "CMYK", "CMYK, Adobe inverted", "cmyk", 4)
    # YCCK: a CMYK stream whose four channels hold Y, Cb, Cr, K (inverted, as Pillow stores them),
    # with the Adobe transform byte changed to 2
    ycck = Image.new("CMYK", (32, 24))
    src = make_image(32, 24, "RGB", 19)
    ycc = src.convert("YCbCr")
    k = make_image(32, 24, "L", 20)
    ycck.putdata([(255 - y, 255 - cb, 255 - cr, 255 - kk)
                  for (y, cb, cr), kk in zip(ycc.getdata(), k.getdata())])
    save("ycck_32x24_q90", patch_adobe_transform(jpg(ycck, quality=90), 2), "CMYK", "YCCK, Adobe transform 2",
         "ycck", 4)
    # progressive streams (libjpeg's default scan script; Pillow optimises their tables)
    save("progressive_64x48", jpg(make_image(64, 48, "RGB", 21), quality=80, progressive=True), "draft",
         "progressive", "ycbcr", 3)
    for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48)]:
        save("progressive_grey_%dx%d" % (w, h), jpg(make_image(w, h, "L", seed=w + 3), quality=75, progressive=True),
             "L", "progressive grey", "grey", 1)
    for (w, h) in [(1, 1), (7, 5), (17, 33)]:
        for sub, nm in [(0, "444"), (1, "422"), (2, "420")]:
            save("progressive_%s_%dx%d" % (nm, w, h),
                 jpg(make_image(w, h, "RGB", seed=w + h + 2), quality=80, subsampling=sub, progressive=True),
                 "draft", "progressive", "ycbcr", 3)
    for w in range(1, 6):
        save("progressive_420_%dx19" % w, jpg(make_image(w, 19, "RGB", seed=w + 60, kind="noise"), quality=96,
                                              subsampling=2, progressive=True), "draft", "progressive narrow",
             "ycbcr", 3)
        save("progressive_420_19x%d" % w, jpg(make_image(19, w, "RGB", seed=w + 70, kind="noise"), quality=96,
                                              subsampling=2, progressive=True), "draft", "progressive low",
             "ycbcr", 3)
    save("progressive_420_64x48_rst2", jpg(make_image(64, 48, "RGB", 22), quality=80, subsampling=2,
                                           restart_marker_blocks=2, progressive=True), "draft",
         "progressive with restarts", "ycbcr", 3)
    save("progressive_grey_64x48_rst3", jpg(make_image(64, 48, "L", 23), quality=80, restart_marker_blocks=3,
                                            progressive=True), "L", "progressive grey with restarts", "grey", 1)
    save("progressive_444_33x17_noise", jpg(make_image(33, 17, "RGB", 24, "noise"), quality=100, subsampling=0,
                                            progressive=True), "draft", "progressive noise", "ycbcr", 3)
    save("progressive_cmyk_32x24", jpg(make_image(32, 24, "CMYK", 25), quality=90, progressive=True), "CMYK",
         "progressive CMYK, Adobe inverted", "cmyk", 4)


# ---- a small baseline encoder: any sampling, any scan split ------------------------------

ZZ = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13,
      6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45,
      38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]
COS = [[math.cos((2 * x + 1) * u * math.pi / 16) * (math.sqrt(0.125) if u == 0 else 0.5) for x in range(8)]
       for u in range(8)]
QT = [2 + ((i % 8) + (i // 8)) * 2 for i in range(64)]
AC_SYMS = [0x00, 0xF0] + [(r << 4) | s for r in range(16) for s in range(1, 11)]
AC_CODE = {s: i for i, s in enumerate(sorted(AC_SYMS))}


def fdct(block):
    tmp = [[sum(COS[u][x] * block[y][x] for x in range(8)) for u in range(8)] for y in range(8)]
    return [[sum(COS[v][y] * tmp[y][u] for y in range(8)) for u in range(8)] for v in range(8)]


class Bits:
    def __init__(self, fill_before_marker=False):
        self.out = bytearray()
        self.acc = 0
        self.n = 0

    def put(self, code, nbits):
        self.acc = (self.acc << nbits) | (code & ((1 << nbits) - 1))
        self.n += nbits
        while self.n >= 8:
            b = (self.acc >> (self.n - 8)) & 0xFF
            self.out.append(b)
            if b == 0xFF:
                self.out.append(0)
            self.n -= 8
        self.acc &= (1 << self.n) - 1

    def flush(self):
        if self.n:
            self.put((1 << (8 - self.n)) - 1, 8 - self.n)


def category(v):
    return abs(v).bit_length()


def put_value(bits, v, cat):
    bits.put(v if v >= 0 else v + (1 << cat) - 1, cat)


def encode_block(bits, coefq, pred):
    dc = coefq[0] - pred
    cat = category(dc)
    assert cat <= 11
    bits.put(cat, 4)  # DC table: symbols 0..11, all 4 bits, code = symbol
    if cat:
        put_value(bits, dc, cat)
    run = 0
    for k in range(1, 64):
        v = coefq[k]
        if v == 0:
            run += 1
        else:
            while run > 15:
                bits.put(AC_CODE[0xF0], 8)
                run -= 16
            cat = category(v)
            assert cat <= 10, cat
            bits.put(AC_CODE[(run << 4) | cat], 8)
            put_value(bits, v, cat)
            run = 0
    if run:
        bits.put(AC_CODE[0x00], 8)
    return coefq[0]


def seg(marker, body):
    return b"\xff" + bytes([marker]) + struct.pack(">H", len(body) + 2) + body


def scene(w, h, comps, seed, style="mixed", qts=None):
    """A picture for the encoders: (mx, my, dims, qblock) with the MCU grid, each component's own size and
    a function (component, bx, by) -> its 64 quantised coefficients in zigzag order."""
    hmax = max(c[1] for c in comps)
    vmax = max(c[2] for c in comps)
    mx = -(-w // (8 * hmax))
    my = -(-h // (8 * vmax))
    rnd = random.Random(seed)
    planes = []
    dims = []
    for (cid, ch_, cv) in comps:
        cw = -(-w * ch_ // hmax)
        chh = -(-h * cv // vmax)
        pw, ph = mx * ch_ * 8, my * cv * 8
        p = [[0] * pw for _ in range(ph)]
        for y in range(ph):
            for x in range(pw):
                sx, sy = min(x, cw - 1), min(y, chh - 1)
                if style == "bands":  # flat bands: most blocks have no AC coefficient at all
                    p[y][x] = 40 + 70 * ((sx * 3) // max(1, cw)) + 3 * cid
                else:
                    p[y][x] = max(0, min(255, int(128 + 100 * math.sin((sx + cid) / 5.0) * math.cos(sy / 4.0)
                                                  + rnd.randrange(-20, 21))))
        planes.append(p)
        dims.append((cw, chh))

    def qblock(ci, bx, by):
        p = planes[ci]
        qt = QT if qts is None else qts[ci]
        blk = [[p[by * 8 + y][bx * 8 + x] - 128 for x in range(8)] for y in range(8)]
        f = fdct(blk)
        return [int(round(f[ZZ[k] // 8][ZZ[k] % 8] / qt[k])) for k in range(64)]

    return mx, my, dims, qblock


def encode_jpeg(w, h, comps, scans, seed, ri=0, fill=False, adobe=None, jfif=True, hdr_extra=b""):
    """comps: list of (id, h, v); scans: list of lists of component indices."""
    mx, my, dims, qblock = scene(w, h, comps, seed)
    out = bytearray(b"\xff\xd8")
    if jfif:
        out += seg(0xE0, b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    if adobe is not None:
        out += seg(0xEE, b"Adobe\x00\x64\x00\x00\x00\x00" + bytes([adobe]))
    out += hdr_extra
    out += seg(0xDB, b"\x00" + bytes(QT))
    out += seg(0xC0, bytes([8]) + struct.pack(">HH", h, w) + bytes([len(comps)]) +
               b"".join(bytes([c[0], (c[1] << 4) | c[2], 0]) for c in comps))
    out += seg(0xC4, b"\x00" + bytes([0, 0, 0, 12] + [0] * 12) + bytes(range(12)))
    out += seg(0xC4, b"\x10" + bytes([0] * 7 + [len(AC_SYMS)] + [0] * 8) + bytes(sorted(AC_SYMS)))
    if ri:
        out += seg(0xDD, struct.pack(">H", ri))
    for sc in scans:
        out += seg(0xDA, bytes([len(sc)]) + b"".join(bytes([comps[i][0], 0x00]) for i in sc) + b"\x00\x3f\x00")
        bits = Bits()
        preds = {i: 0 for i in sc}
        inter = len(sc) > 1
        if inter:
            total = mx * my
        else:
            cw, chh = dims[sc[0]]
            bw, bh = -(-cw // 8), -(-chh // 8)
            total = bw * bh
        rst = 0
        for m in range(total):
            if ri and m and m % ri == 0:
                bits.flush()
                if fill:
                    bits.out.append(0xFF)
                bits.out += bytes([0xFF, 0xD0 + rst])
                rst = (rst + 1) & 7
                preds = {i: 0 for i in sc}
            for i in sc:
                if inter:
                    for by in range(comps[i][2]):
                        for bx in range(comps[i][1]):
                            X = (m % mx) * comps[i][1] + bx
                            Y = (m // mx) * comps[i][2] + by
                            preds[i] = encode_block(bits, qblock(i, X, Y), preds[i])
                else:
                    preds[i] = encode_block(bits, qblock(i, m % bw, m // bw), preds[i])
        bits.flush()
        out += bits.out
        if fill:
            out.append(0xFF)
    out += b"\xff\xd9"
    return bytes(out)


# ---- a small progressive encoder: any scan script (the algorithm of libjpeg's jcphuff) ----------

# Huffman tables for the progressive scans: every symbol that can occur, with codes of many lengths
# (2 to 15 bits), so that both the table lookup and the slow path of the decoder are used. Table 1 is
# the same symbols in the opposite order of likelihood, so a scan that takes the wrong table fails.
PAC_SYMS = sorted(set(AC_SYMS + [r << 4 for r in range(1, 15)]))
PAC_COUNTS = [0, 1, 1, 2, 4, 8, 16, 0, 0, 100, 0, 0, 0, 0, 44, 0]  # 176 symbols


def priority(sym):
    r, sz = sym >> 4, sym & 15
    return (r + sz if sz else r + 1, sz, r)


def make_table(counts, vals):
    """(DHT body, {symbol: (code, length)}) of the canonical code with `counts` per length."""
    assert sum(counts) == len(vals)
    code, k, codes = 0, 0, {}
    for ln in range(1, 17):
        for _ in range(counts[ln - 1]):
            codes[vals[k]] = (code, ln)
            code += 1
            k += 1
        code <<= 1
    return bytes(counts) + bytes(vals), codes


AC_VALS = [sorted(PAC_SYMS, key=priority), sorted(PAC_SYMS, key=priority, reverse=True)]
DC_TABLES = [make_table([0, 0, 0, 12] + [0] * 12, list(range(12))),
             make_table([0, 2, 2, 0, 7, 1] + [0] * 10, list(range(12)))]
AC_TABLES = [make_table(PAC_COUNTS, v) for v in AC_VALS]


class ProgState:
    """The entropy coder of one scan: the end-of-band run, the correction bits held back behind it."""

    def __init__(self, bits, dct, act):
        self.bits, self.dct, self.act = bits, dct, act
        self.eobrun = 0
        self.be = []

    def sym(self, table, s):
        code, ln = table[s]
        self.bits.put(code, ln)

    def emit_eobrun(self):
        if self.eobrun > 0:
            nb = self.eobrun.bit_length() - 1
            self.sym(self.act, nb << 4)
            if nb:
                self.bits.put(self.eobrun, nb)
            self.eobrun = 0
            for b in self.be:
                self.bits.put(b, 1)
            self.be = []

    def dc_first(self, coef, al, pred):
        v = coef[0] >> al
        diff = v - pred
        cat = category(diff)
        self.sym(self.dct, cat)
        if cat:
            put_value(self.bits, diff, cat)
        return v

    def dc_refine(self, coef, al):
        self.bits.put((coef[0] >> al) & 1, 1)

    def ac_first(self, coef, ss, se, al):
        r = 0
        for k in range(ss, se + 1):
            v = coef[k]
            t = (-v >> al) if v < 0 else (v >> al)
            if t == 0:
                r += 1
                continue
            self.emit_eobrun()
            while r > 15:
                self.sym(self.act, 0xF0)
                r -= 16
            nb = t.bit_length()
            assert nb <= 10
            self.sym(self.act, (r << 4) | nb)
            self.bits.put(t if v > 0 else ~t, nb)
            r = 0
        if r > 0:
            self.eobrun += 1
            if self.eobrun == 0x7FFF:
                self.emit_eobrun()

    def ac_refine(self, coef, ss, se, al):
        absv = {k: abs(coef[k]) >> al for k in range(ss, se + 1)}
        eob = 0
        for k in range(ss, se + 1):
            if absv[k] == 1:
                eob = k
        r = 0
        br = []
        for k in range(ss, se + 1):
            t = absv[k]
            if t == 0:
                r += 1
                continue
            while r > 15 and k <= eob:
                self.emit_eobrun()
                self.sym(self.act, 0xF0)
                r -= 16
                for b in br:
                    self.bits.put(b, 1)
                br = []
            if t > 1:
                br.append(t & 1)
                continue
            self.emit_eobrun()
            self.sym(self.act, (r << 4) | 1)
            self.bits.put(1 if coef[k] >= 0 else 0, 1)
            for b in br:
                self.bits.put(b, 1)
            br = []
            r = 0
        if r > 0 or br:
            self.eobrun += 1
            self.be += br
            if self.eobrun == 0x7FFF or len(self.be) > 900:
                self.emit_eobrun()


def simple_script(ncomp, ycc):
    """libjpeg's default progression (jpeg_simple_progression): (components, Ss, Se, Ah, Al) per scan."""
    allc = list(range(ncomp))
    if ncomp == 3 and ycc:
        return [(allc, 0, 0, 0, 1), ([0], 1, 5, 0, 2), ([2], 1, 63, 0, 1), ([1], 1, 63, 0, 1),
                ([0], 6, 63, 0, 2), ([0], 1, 63, 2, 1), (allc, 0, 0, 1, 0), ([2], 1, 63, 1, 0),
                ([1], 1, 63, 1, 0), ([0], 1, 63, 1, 0)]
    sc = [(allc, 0, 0, 0, 1)]
    for c in allc:
        sc.append(([c], 1, 5, 0, 2))
    for c in allc:
        sc.append(([c], 6, 63, 0, 2))
    for c in allc:
        sc.append(([c], 1, 63, 2, 1))
    sc.append((allc, 0, 0, 1, 0))
    for c in allc:
        sc.append(([c], 1, 63, 1, 0))
    return sc


def encode_prog(w, h, comps, script, seed, ri=0, adobe=None, jfif=True, style="mixed", dht_per_scan=False,
                two_tables=True):
    """A progressive stream. comps: (id, h, v) each; script: (component indexes, Ss, Se, Ah, Al) per scan."""
    qts = [[QT[k] if c == 0 or not two_tables else 3 + (k * 3) // 2 for k in range(64)] for c in range(len(comps))]
    mx, my, dims, qblock = scene(w, h, comps, seed, style, qts)
    cache = {}

    def blk(ci, X, Y):
        if (ci, X, Y) not in cache:
            cache[(ci, X, Y)] = qblock(ci, X, Y)
        return cache[(ci, X, Y)]

    tsel = lambda ci: 0 if ci == 0 or not two_tables else 1
    out = bytearray(b"\xff\xd8")
    if jfif:
        out += seg(0xE0, b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    if adobe is not None:
        out += seg(0xEE, b"Adobe\x00\x64\x00\x00\x00\x00" + bytes([adobe]))
    out += seg(0xDB, b"\x00" + bytes(qts[0]))
    if two_tables:
        out += seg(0xDB, b"\x01" + bytes(qts[1 % len(comps)] if len(comps) > 1 else qts[0]))
    out += seg(0xC2, bytes([8]) + struct.pack(">HH", h, w) + bytes([len(comps)]) +
               b"".join(bytes([c[0], (c[1] << 4) | c[2], tsel(i)]) for i, c in enumerate(comps)))
    if not dht_per_scan:
        for t in (0, 1) if two_tables else (0,):
            out += seg(0xC4, bytes([0x00 + t]) + DC_TABLES[t][0])
            out += seg(0xC4, bytes([0x10 + t]) + AC_TABLES[t][0])
    if ri:
        out += seg(0xDD, struct.pack(">H", ri))
    for (sc, ss, se, ah, al) in script:
        isdc = ss == 0
        if dht_per_scan:
            for t in sorted({tsel(i) for i in sc}):
                if isdc and ah == 0:
                    out += seg(0xC4, bytes([0x00 + t]) + DC_TABLES[t][0])
                if not isdc:
                    out += seg(0xC4, bytes([0x10 + t]) + AC_TABLES[t][0])
        out += seg(0xDA, bytes([len(sc)]) + b"".join(bytes([comps[i][0], (tsel(i) << 4) | tsel(i)]) for i in sc) +
                   bytes([ss, se, (ah << 4) | al]))
        bits = Bits()
        st = ProgState(bits, DC_TABLES[tsel(sc[0])][1], AC_TABLES[tsel(sc[0])][1])
        preds = {i: 0 for i in sc}
        inter = len(sc) > 1
        if inter:
            total = mx * my
        else:
            cw, chh = dims[sc[0]]
            bw, bh = -(-cw // 8), -(-chh // 8)
            total = bw * bh

        def one(i, X, Y):
            c = blk(i, X, Y)
            if isdc:
                st.dct = DC_TABLES[tsel(i)][1]
                if ah == 0:
                    preds[i] = st.dc_first(c, al, preds[i])
                else:
                    st.dc_refine(c, al)
            elif ah == 0:
                st.ac_first(c, ss, se, al)
            else:
                st.ac_refine(c, ss, se, al)

        rst = 0
        for m in range(total):
            if ri and m and m % ri == 0:
                st.emit_eobrun()
                bits.flush()
                bits.out += bytes([0xFF, 0xD0 + rst])
                rst = (rst + 1) & 7
                preds = {i: 0 for i in sc}
            for i in sc:
                if inter:
                    for by in range(comps[i][2]):
                        for bx in range(comps[i][1]):
                            one(i, (m % mx) * comps[i][1] + bx, (m // mx) * comps[i][2] + by)
                else:
                    one(i, m % bw, m // bw)
        st.emit_eobrun()
        bits.flush()
        out += bits.out
    out += b"\xff\xd9"
    return bytes(out)


def per_component(ncomp, bands, al=0):
    """A script of whole-component AC scans: DC for all, then the bands one component after the other."""
    sc = [(list(range(ncomp)), 0, 0, 0, 0)]
    for (ss, se) in bands:
        for c in range(ncomp):
            sc.append(([c], ss, se, 0, al))
    return sc


def deep_script(ncomp, bands, steps):
    """Successive approximation in `steps` bits: DC and every band sent `steps` bits high, then refined."""
    allc = list(range(ncomp))
    sc = [(allc, 0, 0, 0, steps)]
    for c in allc:
        for (ss, se) in bands:
            sc.append(([c], ss, se, 0, steps))
    for al in range(steps - 1, -1, -1):
        sc.append((allc, 0, 0, al + 1, al))
        for c in allc:
            for (ss, se) in bands:
                sc.append(([c], ss, se, al + 1, al))
    return sc


def progressive_set():
    ycc = lambda *spec: [(i + 1, h, v) for i, (h, v) in enumerate(spec)]
    c420 = ycc((2, 2), (1, 1), (1, 1))
    c444 = ycc((1, 1), (1, 1), (1, 1))
    four = [(1, 1, 1), (2, 1, 1), (3, 1, 1), (4, 1, 1)]
    cases = [
        ("enc_prog_default_420_35x19", 35, 19, c420, simple_script(3, True), {}),
        ("enc_prog_default_444_17x33", 17, 33, c444, simple_script(3, True), {"dht_per_scan": True}),
        ("enc_prog_grey_h2v2_20x20", 20, 20, [(1, 2, 2)], simple_script(1, False), {}),
        ("enc_prog_nosa_420_35x19", 35, 19, c420, per_component(3, [(1, 5), (6, 63)]), {"dht_per_scan": True}),
        ("enc_prog_dcfirst_422_33x20", 33, 20, ycc((2, 1), (1, 1), (1, 1)), per_component(3, [(1, 63)]), {}),
        ("enc_prog_deep3_444_24x16", 24, 16, c444, deep_script(3, [(1, 63)], 3), {}),
        ("enc_prog_deep2_420_40x24", 40, 24, c420, deep_script(3, [(1, 9), (10, 63)], 2), {"style": "bands"}),
        ("enc_prog_rst_420_48x24", 48, 24, c420, simple_script(3, True), {"ri": 3}),
        ("enc_prog_rst_nosa_420_32x24", 32, 24, c420, per_component(3, [(1, 63)]), {"ri": 2}),
        ("enc_prog_four_24x16", 24, 16, four, simple_script(4, False), {"jfif": False, "adobe": 0}),
        ("enc_prog_odd_40x27", 40, 27, ycc((2, 2), (2, 1), (1, 2)), simple_script(3, True), {}),
        ("enc_prog_h4_41x9", 41, 9, ycc((4, 1), (1, 1), (2, 1)), simple_script(3, True), {}),
        ("enc_prog_v4_9x41", 9, 41, ycc((1, 4), (1, 1), (1, 2)), simple_script(3, True), {}),
        ("enc_prog_grey_8x8", 8, 8, [(1, 1, 1)], simple_script(1, False), {}),
        ("enc_prog_bands_grey_96x40", 96, 40, [(1, 1, 1)], simple_script(1, False), {"style": "bands"}),
        ("enc_prog_bands_420_96x40", 96, 40, c420, simple_script(3, True), {"style": "bands"}),
        ("enc_prog_bands_rst_grey_96x40", 96, 40, [(1, 1, 1)], deep_script(1, [(1, 63)], 2),
         {"style": "bands", "ri": 7}),
    ]
    for n in range(1, 6):
        cases.append(("enc_prog_420_%dx7" % n, n, 7, c420, simple_script(3, True), {}))
        cases.append(("enc_prog_420_7x%d" % n, 7, n, c420, simple_script(3, True), {}))
    for (name, w, h, comps, script, kw) in cases:
        data = encode_prog(w, h, comps, script, seed=w * 17 + h, **kw)
        n = len(comps)
        save(name, data, "L" if n == 1 else ("CMYK" if n == 4 else "draft"), "own progressive encoder",
             "grey" if n == 1 else ("cmyk" if n == 4 else "ycbcr"), n)
    # a legal stream of 128 scans (one coefficient per scan): more than the decoder accepts
    many = [([0], 0, 0, 0, 1), ([0], 0, 0, 1, 0)]
    many += [([0], k, k, 0, 1) for k in range(1, 64)] + [([0], k, k, 1, 0) for k in range(1, 64)]
    with open(os.path.join(HERE, "enc_prog_many_scans_8x8.jpg"), "wb") as f:
        f.write(encode_prog(8, 8, [(1, 1, 1)], many, seed=5))
    # a legal stream of 896 scans: every coefficient first sent 13 bits high, then refined bit by bit
    deep = [([0], 0, 0, 0, 13)] + [([0], 0, 0, 14 - al, 13 - al) for al in range(1, 14)]
    for k in range(1, 64):
        deep += [([0], k, k, 0, 13)] + [([0], k, k, 14 - al, 13 - al) for al in range(1, 14)]
    with open(os.path.join(HERE, "enc_prog_deep_scans_8x8.jpg"), "wb") as f:
        f.write(encode_prog(8, 8, [(1, 1, 1)], deep, seed=5))


def encoder_set():
    ycc = lambda *spec: [(i + 1, h, v) for i, (h, v) in enumerate(spec)]
    cases = [
        ("enc_420_nonint_35x19", 35, 19, ycc((2, 2), (1, 1), (1, 1)), [[0], [1], [2]], 0, False),
        ("enc_420_inter_35x19", 35, 19, ycc((2, 2), (1, 1), (1, 1)), [[0, 1, 2]], 0, False),
        ("enc_odd_sampling_40x27", 40, 27, ycc((2, 2), (2, 1), (1, 2)), [[0, 1, 2]], 0, False),
        ("enc_h4_sampling_41x9", 41, 9, ycc((4, 1), (1, 1), (2, 1)), [[0, 1, 2]], 0, False),
        ("enc_v4_sampling_9x41", 9, 41, ycc((1, 4), (1, 1), (1, 2)), [[0, 1, 2]], 0, False),
        ("enc_two_scans_33x20", 33, 20, ycc((2, 1), (1, 1), (1, 1)), [[0], [1, 2]], 0, False),
        ("enc_rst_fill_48x24", 48, 24, ycc((2, 2), (1, 1), (1, 1)), [[0, 1, 2]], 2, True),
        ("enc_nonint_rst_32x24", 32, 24, ycc((2, 2), (1, 1), (1, 1)), [[0], [1], [2]], 3, False),
        ("enc_grey_h2v2_20x20", 20, 20, [(1, 2, 2)], [[0]], 0, False),
        ("enc_four_comp_24x16", 24, 16, [(1, 1, 1), (2, 1, 1), (3, 1, 1), (4, 1, 1)], [[0, 1, 2, 3]], 0, False),
    ]
    for (name, w, h, comps, scans, ri, fill) in cases:
        data = encode_jpeg(w, h, comps, scans, seed=w * 31 + h, ri=ri, fill=fill, jfif=len(comps) != 4,
                           adobe=0 if len(comps) == 4 else None)
        n = len(comps)
        save(name, data, "L" if n == 1 else ("CMYK" if n == 4 else "draft"), "own encoder",
             "grey" if n == 1 else ("cmyk" if n == 4 else "ycbcr"), n)
    # four components with a JFIF segment and no Adobe segment: CMYK, not inverted
    four = [(1, 1, 1), (2, 1, 1), (3, 1, 1), (4, 1, 1)]
    save("enc_cmyk_jfif_24x16", encode_jpeg(24, 16, four, [[0, 1, 2, 3]], seed=77, jfif=True, adobe=None),
         "CMYK", "four components, JFIF, no Adobe", "cmyk", 4, rgb=False)


def twocomp_set():
    """Streams of two components, which no marker gives a meaning (PDF files hold such images)."""
    two = lambda *spec: [(i + 1, h, v) for i, (h, v) in enumerate(spec)]
    both = [[0, 1]]
    streams = {
        "two_444_33x17": encode_jpeg(33, 17, two((1, 1), (1, 1)), both, seed=1, jfif=False),
        "two_422_35x19": encode_jpeg(35, 19, two((2, 1), (1, 1)), both, seed=2, jfif=False),
        "two_420_35x19": encode_jpeg(35, 19, two((2, 2), (1, 1)), both, seed=3),
        "two_first_low_35x19": encode_jpeg(35, 19, two((1, 1), (2, 2)), both, seed=4, jfif=False),
        "two_rst2_420_60x40": encode_jpeg(60, 40, two((2, 2), (1, 1)), both, seed=5, ri=2, jfif=False),
        "two_scans_440_35x40": encode_jpeg(35, 40, two((1, 2), (1, 1)), [[0], [1]], seed=6, jfif=False),
        "two_prog_420_35x19": encode_prog(35, 19, two((2, 2), (1, 1)), simple_script(2, False), seed=7, jfif=False),
    }
    folder = os.path.join(HERE, "twocomp")
    os.makedirs(folder, exist_ok=True)
    for name, data in streams.items():
        with open(os.path.join(folder, name + ".jpg"), "wb") as f:
            f.write(data)


def fnv(data):
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h
def scaled_digests(folder):
    """One line `name divisor width height digest` per fixture and scale Pillow can give."""
    lines = []
    for f in sorted(os.listdir(folder)):
        if not f.endswith(".jpg"):
            continue
        for d in (2, 4, 8):
            im = Image.open(os.path.join(folder, f))
            w, h = im.size
            im.draft("YCbCr" if im.mode == "RGB" else im.mode, (max(1, w // d), max(1, h // d)))
            try:
                im.load()
            except OSError:
                print('unreadable:', f, d, file=sys.stderr)
                continue
            if im.size != (1 + (w - 1) // d, 1 + (h - 1) // d):
                continue  # Pillow does not reduce a side below one sample asked for
            data = im.tobytes()
            if im.mode == "CMYK":
                data = bytes(255 - v for v in data)  # Pillow undoes the Adobe inversion
            lines.append("%s %d %d %d %016x" % (f[:-4], d, im.size[0], im.size[1], fnv(data)))
    return lines


if __name__ == "__main__":
    twocomp_set()
    if sys.argv[1:] == ["twocomp"]:
        sys.exit()
    pillow_set()
    encoder_set()
    progressive_set()
    with open(os.path.join(HERE, "index.txt"), "w") as f:
        f.write("\n".join(index) + "\n")
    with open(os.path.join(HERE, "scaled.txt"), "w") as f:
        f.write("\n".join(scaled_digests(HERE)) + "\n")
    print(len(index), "fixtures,", sum(os.path.getsize(os.path.join(HERE, x)) for x in os.listdir(HERE)), "bytes")
