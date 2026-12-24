## Perturbed the Y offset and weight, read alpha instead of blue, swapped stored
## channels, changed the CMYK mask and grey copy, padded with zero and wrote
## one extra byte. Dropped each alternating bias and halved constant results.
## Added a nonlinear Y term, truncated large sums, doubled the top row and
## used 0 and 3 instead of 1 and 2 for box rounding.
## Removed each length check separately with backing storage beyond short views.
## Changed the fixed-point Y offset, Y weights and Cr weights, and made a
## hostile row dimension behave like a valid small dimension.

import std/[algorithm, assertions, random]
import nimJPEGio/[input, downsampling]

const Guard = 173'u8

proc buffer(n: int): seq[byte] =
  result = newSeq[byte](n + 1)
  result.fill(Guard)

block colours:
  # For full red, Y = 19595*255/65536 = 76.24, Cb = 128 - 11059*255/65536
  # = 84.97 and Cr = 128 + 255/2 = 255.5 (ties down). Green gives
  # 149.68, 43.53, 21.23 and blue 29.07, 255.5, 107.26. Subtract Y from
  # 255 and chroma from 256 before rounding for the complementary colours.
  const rgb = [
    255'u8, 255, 255, 0, 0, 0, 97, 97, 97, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 255, 255,
    255, 0, 255, 255, 255, 0,
  ]
  var y, cb, cr = buffer(9)
  rgbRow(rgb, y, cb, cr, 9, 9, false, true)
  doAssert y == @[255'u8, 0, 97, 76, 150, 29, 179, 105, 226, Guard], "literal Y"
  doAssert cb == @[128'u8, 128, 128, 85, 44, 255, 171, 212, 0, Guard], "literal Cb"
  doAssert cr == @[128'u8, 128, 128, 255, 21, 107, 0, 235, 149, Guard], "literal Cr"

block libjpegRounding:
  const rgb = [0'u8, 8, 86, 0, 80, 246, 0, 1, 124, 0, 52, 184]
  var y, cb, cr = buffer(4)
  rgbRow(rgb, y, cb, cr, 4, 4, false, true)
  doAssert y == @[14'u8, 75, 15, 52, Guard], "libjpeg Y rounding bytes"
  doAssert cb == @[168'u8, 224, 190, 203, Guard], "libjpeg Cb rounding bytes"
  doAssert cr == @[118'u8, 75, 117, 91, Guard], "libjpeg Cr rounding bytes"

block equations:
  const step = when defined(release): 1 else: 7
  var rgb: array[768, byte]
  var y, cb, cr = buffer(256)
  for r in countup(0, 255, step):
    for g in countup(0, 255, step):
      for b in 0 .. 255:
        rgb[3 * b] = byte(r)
        rgb[3 * b + 1] = byte(g)
        rgb[3 * b + 2] = byte(b)
      rgbRow(rgb, y, cb, cr, 256, 256, false, true)
      for b in 0 .. 255:
        # Exact thousandths of Y. Divide B-Y by 1.772 and R-Y by 1.402.
        let luma = 299 * r + 587 * g + 114 * b
        doAssert abs(1000 * int(y[b]) - luma) <= 1000, "Y equation"
        doAssert abs(1772 * (int(cb[b]) - 128) - (1000 * b - luma)) <= 1772,
          "Cb equation"
        doAssert abs(1402 * (int(cr[b]) - 128) - (1000 * r - luma)) <= 1402,
          "Cr equation"
      doAssert y[^1] == Guard and cb[^1] == Guard and cr[^1] == Guard

proc checkRows(w: int, rng: var Rand) =
  let padded = (w + 15) div 16 * 16
  var grey = newSeq[byte](w)
  var rgb = newSeq[byte](3 * w)
  var rgba = newSeq[byte](4 * w)
  for x in 0 ..< w:
    for j in 0 .. 3:
      rgba[4 * x + j] = byte(rng.rand(255))
    for j in 0 .. 2:
      rgb[3 * x + j] = rgba[4 * x + j]
    grey[x] = rgb[3 * x]
  var mono = buffer(padded)
  greyRow(grey, mono, w, padded)
  for x in 0 ..< padded:
    doAssert mono[x] == grey[min(x, w - 1)], "grey edge"
  doAssert mono[^1] == Guard, "grey guard"
  for ycc in [false, true]:
    var a, b, c, d, e, f = buffer(padded)
    rgbRow(rgb, a, b, c, w, padded, false, ycc)
    rgbRow(rgba, d, e, f, w, padded, true, ycc)
    doAssert a == d and b == e and c == f, "alpha ignored"
    for x in 0 ..< padded:
      let i = min(x, w - 1)
      if not ycc:
        doAssert [a[x], b[x], c[x]] == [rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2]],
          "stored RGB"
      doAssert [a[x], b[x], c[x]] == [a[i], b[i], c[i]], "RGB edge"
    doAssert a[^1] == Guard and b[^1] == Guard and c[^1] == Guard
  for invert in [false, true]:
    var c, m, y, k = buffer(padded)
    cmykRow(rgba, c, m, y, k, w, padded, invert)
    for x in 0 ..< padded:
      for j, v in [c[x], m[x], y[x], k[x]]:
        let sample = rgba[4 * min(x, w - 1) + j]
        doAssert v == (if invert: 255 - sample else: sample), "CMYK sample"
    for v in [c[^1], m[^1], y[^1], k[^1]]:
      doAssert v == Guard

block widths:
  var rng = initRand(765)
  for w in [1, 2, 7, 8, 9, 17, 4096]:
    checkRows(w, rng)

block filters:
  var a, b = buffer(4)
  let pairs = [0'u8, 1, 0, 1, 0, 1, 0, 1]
  h2v1(pairs, a, 4)
  h2v2(pairs, pairs, b, 4)
  doAssert a == @[0'u8, 1, 0, 1, Guard], "pair bias"
  doAssert b == @[0'u8, 1, 0, 1, Guard], "box bias"
  h2v2(pairs, [2'u8, 0, 0, 0, 2, 0, 0, 0], b, 4)
  doAssert b == @[1'u8, 0, 1, 0, Guard], "box near ties"
  var row, zero: array[128, byte]
  for v in 0 .. 255:
    row.fill(byte(v))
    var horizontal, box = buffer(64)
    h2v1(row, horizontal, 64)
    h2v2(row, row, box, 64)
    for i in 0 ..< 64:
      doAssert horizontal[i] == byte(v), "constant pair"
      doAssert box[i] == byte(v), "constant box"
    doAssert horizontal[^1] == Guard and box[^1] == Guard
  h2v2(row, zero, b, 4)
  doAssert b == @[127'u8, 128, 127, 128, Guard], "opposite rows"

block invalid:
  var src: array[8, byte]
  var a, b, c, d = buffer(3)
  let intact = buffer(3)
  a[0] = 0
  greyRow(src, a.toOpenArray(1, 3), 0, 3)
  a[0] = Guard
  doAssert a == intact, "zero width"
  greyRow(src, a, 2, 1)
  doAssert a == intact, "short padding"
  greyRow(src.toOpenArray(0, 0), a, 2, 3)
  doAssert a == intact, "short pixels"
  greyRow(src, a.toOpenArray(0, 1), 2, 3)
  doAssert a == intact, "short capacity"
  for rgba in [false, true]:
    let last = if rgba: 6 else: 4
    rgbRow(src.toOpenArray(0, last), a, b, c, 2, 3, rgba, true)
    for i in 0 .. 2:
      rgbRow(
        src,
        a.toOpenArray(0, 2 - ord(i == 0)),
        b.toOpenArray(0, 2 - ord(i == 1)),
        c.toOpenArray(0, 2 - ord(i == 2)),
        2,
        3,
        rgba,
        false,
      )
    doAssert a == intact and b == intact and c == intact, "short RGB"
  cmykRow(src.toOpenArray(0, 6), a, b, c, d, 2, 3, false)
  for i in 0 .. 3:
    cmykRow(
      src,
      a.toOpenArray(0, 2 - ord(i == 0)),
      b.toOpenArray(0, 2 - ord(i == 1)),
      c.toOpenArray(0, 2 - ord(i == 2)),
      d.toOpenArray(0, 2 - ord(i == 3)),
      2,
      3,
      false,
    )
  doAssert a == intact and b == intact and c == intact and d == intact, "short CMYK"
  h2v1(src.toOpenArray(0, 4), a, 3)
  doAssert a == intact, "short pair input"
  h2v1(src, a.toOpenArray(0, 1), 3)
  doAssert a == intact, "short pair output"
  h2v2(src.toOpenArray(0, 4), src, a, 3)
  h2v2(src, src.toOpenArray(0, 4), a, 3)
  doAssert a == intact, "short box input"
  h2v2(src, src, a.toOpenArray(0, 1), 3)
  doAssert a == intact, "short box output"
  for bad in [low(int), -1, high(int)]:
    greyRow(src, a, bad, 3)
    rgbRow(src, a, b, c, bad, 3, false, true)
    rgbRow(src, a, b, c, bad, 3, true, true)
    cmykRow(src, a, b, c, d, bad, 3, false)
    doAssert a == intact and b == intact and c == intact and d == intact,
      "invalid width"
    greyRow(src, a, 2, bad)
    rgbRow(src, a, b, c, 2, bad, false, true)
    rgbRow(src, a, b, c, 2, bad, true, true)
    cmykRow(src, a, b, c, d, 2, bad, false)
    doAssert a == intact and b == intact and c == intact and d == intact,
      "invalid padded width"
    h2v1(src, a, bad)
    h2v2(src, src, a, bad)
    doAssert a == intact, "invalid filter count"
