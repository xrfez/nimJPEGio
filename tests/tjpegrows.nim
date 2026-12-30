## Perturbed the Y offset and weight, read alpha instead of blue, swapped stored
## channels, changed the CMYK mask and grey copy, padded with zero and wrote
## one extra byte. Dropped each alternating bias and halved constant results.
## Added a nonlinear Y term, truncated large sums, doubled the top row and
## used 0 and 3 instead of 1 and 2 for box rounding.
## Removed each length check separately with backing storage beyond short views.
## Changed the fixed-point Y offset, Y weights and Cr weights, and made a
## hostile row dimension behave like a valid small dimension.
## In the RGB to YCbCr conversion, changed each weight and each rounding constant
## by one, swapped a difference, converted one sample too few and one too many, read
## alpha as blue, and left out the complement of CMY and the conversion of YCCK.
## For rows stored bottom-up, ignored the option (in every call, in the one with a
## caller's tables and in `writeJpeg` alone), turned the rows from `height` instead of
## `height - 1`, turned them inside each MCU row only, began padded rows one byte late,
## and allowed a buffer one byte short, with a stride and without.
## Discarded alpha even when compositing was requested, then composited with
## jaDiscard. Skipped the last alpha in the opaque scan, used straight math for
## premultiplied samples, reversed the blend channels, kept colour at alpha zero,
## wrapped bright results, and changed the rounding bias.

import std/[algorithm, assertions, os, random, tempfiles]
import nimJPEGio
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

func ycc(r, g, b: int): array[3, byte] =
  ## libjpeg's equations as they stand on paper, for one pixel.
  const Centre = 128 * 65536 + 32767
  [
    byte((19595 * r + 38470 * g + 7471 * b + 32768) div 65536),
    byte((Centre - 11059 * r - 21709 * g + 32768 * b) div 65536),
    byte((Centre + 32768 * r - 27439 * g - 5329 * b) div 65536),
  ]

block equations:
  # Every colour there is.
  var rgb: array[768, byte]
  var y, cb, cr = buffer(256)
  for r in 0 .. 255:
    for g in 0 .. 255:
      for b in 0 .. 255:
        rgb[3 * b] = byte(r)
        rgb[3 * b + 1] = byte(g)
        rgb[3 * b + 2] = byte(b)
      rgbRow(rgb, y, cb, cr, 256, 256, false, true)
      for b in 0 .. 255:
        if [y[b], cb[b], cr[b]] != ycc(r, g, b):
          doAssert false, "equations at " & $[r, g, b]
        # Exact thousandths of Y. Divide B-Y by 1.772 and R-Y by 1.402.
        let luma = 299 * r + 587 * g + 114 * b
        if abs(1000 * int(y[b]) - luma) > 1000 or
            abs(1772 * (int(cb[b]) - 128) - (1000 * b - luma)) > 1772 or
            abs(1402 * (int(cr[b]) - 128) - (1000 * r - luma)) > 1402:
          doAssert false, "JFIF equations at " & $[r, g, b]
      doAssert y[^1] == Guard and cb[^1] == Guard and cr[^1] == Guard

proc checkYcck(cmyk: openArray[byte], w, padded: int, invert: bool) =
  # The colour is that of the RGB pixels 255 - C, 255 - M, 255 - Y, K stays.
  var rgb = newSeq[byte](3 * w)
  for x in 0 ..< w:
    for j in 0 .. 2:
      let ink = cmyk[4 * x + j]
      rgb[3 * x + j] =
        if invert:
          ink
        else:
          255 - ink
  var a, b, c, y, cb, cr, k = buffer(padded)
  rgbRow(rgb, a, b, c, w, padded, false, true)
  ycckRow(cmyk, y, cb, cr, k, w, padded, invert)
  doAssert y == a and cb == b and cr == c, "YCCK colour"
  for x in 0 ..< padded:
    let key = cmyk[4 * min(x, w - 1) + 3]
    doAssert k[x] == (if invert: 255 - key else: key), "YCCK key"
  doAssert k[^1] == Guard

proc checkRows(w, padded: int, rng: var Rand) =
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
      else:
        doAssert [a[x], b[x], c[x]] ==
          ycc(int(rgb[3 * i]), int(rgb[3 * i + 1]), int(rgb[3 * i + 2])),
          "converted RGB"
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
    checkYcck(rgba, w, padded, invert)

block widths:
  var rng = initRand(765)
  for w in 1 .. 40:
    checkRows(w, w, rng)
    checkRows(w, w + 1 + w mod 16, rng)
  checkRows(4096, 4096, rng)
  checkRows(4099, 4112, rng)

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

type Rows = object ## One picture, its rows stored both ways.
  width, height, stride: int
  topDown: seq[byte] ## tightly packed
  bottomUp: seq[byte] ## `stride` apart, the last row in memory without its padding

func channels(layout: JpegLayout): int =
  case layout
  of jlGrey: 1
  of jlRgb, jlBgr: 3
  of jlRgba, jlCmyk, jlBgra: 4

proc storedRows(
    width, height, padding: int, layout: JpegLayout, sentinel: byte, seed: int
): Rows =
  ## Random pixels, with `sentinel` in the bytes between the rows.
  var rng = initRand(seed)
  let rowBytes = width * layout.channels
  result = Rows(width: width, height: height, stride: rowBytes + padding)
  result.topDown = newSeq[byte](rowBytes * height)
  for sample in result.topDown.mitems:
    sample = byte(rng.rand(255))
  result.bottomUp = newSeq[byte](result.stride * (height - 1) + rowBytes)
  result.bottomUp.fill(sentinel)
  for y in 0 ..< height:
    let start = (height - 1 - y) * result.stride
    for x in 0 ..< rowBytes:
      result.bottomUp[start + x] = result.topDown[y * rowBytes + x]

proc callerTables(opts: JpegEncodeOptions): JpegTables =
  var stream: seq[byte] = @[]
  doAssert writeJpegTables(opts, stream) == jsOk
  doAssert readJpegTables(stream, result) == jsOk

proc checkCalls(rows: Rows, plain, turned: JpegEncodeOptions, label: string) =
  ## Every call that encodes a buffer to memory gives the file of the turned rows.
  let tables = callerTables(plain)
  var
    enc: JpegEncoder
    expected, got, reused, tile, turnedTile: seq[byte] = @[]
  doAssert encodeJpeg(rows.topDown, rows.width, rows.height, expected, plain) == jsOk,
    label
  doAssert encodeJpeg(rows.bottomUp, rows.width, rows.height, got, turned) == jsOk,
    label
  doAssert got == expected, label & " differs from the rows turned by hand"
  doAssert encodeJpeg(enc, rows.bottomUp, rows.width, rows.height, reused, turned) ==
    jsOk, label
  doAssert reused == expected, label & " with an encoder"
  doAssert encodeJpeg(enc, rows.topDown, rows.width, rows.height, tables, tile, plain) ==
    jsOk, label
  doAssert encodeJpeg(
    enc, rows.bottomUp, rows.width, rows.height, tables, turnedTile, turned
  ) == jsOk, label
  doAssert turnedTile == tile, label & " with a caller's tables"

proc checkShort(rows: Rows, opts: JpegEncodeOptions, label: string) =
  ## One byte less than the rows need is refused and `dst` stays as it was.
  let tables = callerTables(opts)
  var
    enc: JpegEncoder
    dst = @[Guard]
  template short(): untyped =
    rows.bottomUp.toOpenArray(0, rows.bottomUp.high - 1)

  doAssert encodeJpeg(short, rows.width, rows.height, dst, opts) == jsBufferSize,
    label & " one byte short"
  doAssert encodeJpeg(enc, short, rows.width, rows.height, tables, dst, opts) ==
    jsBufferSize, label & " one byte short with a caller's tables"
  doAssert dst == @[Guard], label & " changed dst"

func models(layout: JpegLayout): seq[JpegColour] =
  case layout
  of jlGrey:
    @[jcGrey]
  of jlCmyk:
    @[jcCmyk, jcYcck]
  else:
    @[jcYCbCr, jcRgb]

block bottomUpRows:
  # Sides below, at and beyond one MCU, none but 16 a multiple of it.
  for layout in JpegLayout:
    for (width, height) in [(1, 1), (5, 3), (17, 16), (19, 35)]:
      # Without a stride, with the exact one and padded with either sentinel.
      for (padding, sentinel) in [(-1, 0'u8), (0, 0'u8), (5, 0'u8), (5, 255'u8)]:
        let rows = storedRows(width, height, max(padding, 0), layout, sentinel, 91)
        for colour in layout.models:
          for subsampling in JpegSubsampling:
            for progressive in [false, true]:
              let plain = JpegEncodeOptions(
                layout: layout,
                colour: colour,
                subsampling: subsampling,
                progressive: progressive,
              )
              var turned = plain
              turned.stride = if padding < 0: 0 else: rows.stride
              turned.bottomUp = true
              let label =
                "bottom-up " & $layout & " " & $colour & " " & $subsampling & " " &
                $width & "x" & $height & " padding " & $padding & " progressive " &
                $progressive
              checkCalls(rows, plain, turned, label)
              checkShort(rows, turned, label)

block bottomUpFile:
  let
    dir = createTempDir("tjpegrows", "")
    path = dir / "rows.jpg"
    rows = storedRows(19, 21, 3, jlBgr, Guard, 92)
    plain = JpegEncodeOptions(layout: jlBgr)
    turned = JpegEncodeOptions(layout: jlBgr, stride: rows.stride, bottomUp: true)
  defer:
    removeDir(dir)
  var expected: seq[byte] = @[]
  doAssert encodeJpeg(rows.topDown, rows.width, rows.height, expected, plain) == jsOk
  doAssert writeJpeg(path, rows.bottomUp, rows.width, rows.height, turned) == jsOk
  doAssert readFile(path) == cast[string](expected), "bottom-up file"

block alphaSamples:
  const white = [255'u8, 255, 255]
  for bgr in [false, true]:
    for (mode, sample, background, expected) in [
      (jaStraight, [255'u8, 0, 0, 0], white, white),
      (jaStraight, [255'u8, 0, 0, 128], white, [255'u8, 127, 127]),
      (jaPremultiplied, [128'u8, 0, 0, 128], white, [255'u8, 127, 127]),
      (jaStraight, [128'u8, 0, 0, 128], white, [191'u8, 127, 127]),
      (jaStraight, [200'u8, 100, 0, 1], white, [255'u8, 254, 254]),
      (jaStraight, [200'u8, 100, 0, 254], white, [200'u8, 101, 1]),
      (jaStraight, [1'u8, 254, 0, 128], [0'u8, 0, 0], [1'u8, 127, 0]),
      (jaPremultiplied, [200'u8, 100, 0, 128], white, [255'u8, 227, 127]),
      (jaPremultiplied, [200'u8, 100, 0, 0], [0'u8, 0, 128], [0'u8, 0, 128]),
      (jaStraight, [255'u8, 25, 10, 0], [0'u8, 0, 128], [0'u8, 0, 128]),
    ]:
      const width = 65
      const padded = 72
      var src: array[4 * width + 8, byte]
      for x in 0 ..< width:
        src[x * 4] = 180
        src[x * 4 + 1] = 90
        src[x * 4 + 2] = 30
        src[x * 4 + 3] = 255
      for i in 0 .. 3:
        src[4 * (width - 1) + i] = sample[i]
      if bgr:
        for x in 0 ..< width:
          swap(src[x * 4], src[x * 4 + 2])
      var r, g, b = buffer(padded)
      rgbRow(src, r, g, b, width, padded, true, false, bgr, mode, background)
      let label = $mode & " " & $sample & " bgr=" & $bgr
      for x in 0 ..< width - 1:
        doAssert [r[x], g[x], b[x]] == [180'u8, 90, 30], "opaque sample " & label
      doAssert [r[width - 1], g[width - 1], b[width - 1]] == expected,
        "last transparent sample " & label
      for x in width ..< padded:
        doAssert [r[x], g[x], b[x]] == expected, "composited right edge " & label
      doAssert [r[^1], g[^1], b[^1]] == [Guard, Guard, Guard]

proc checkAlphaWrites(
    rows: Rows,
    rgb: openArray[byte],
    output: JpegOutput,
    opts: JpegEncodeOptions,
    enc: var JpegEncoder,
    path: string,
) =
  let
    w = rows.width
    h = rows.height
    label = $opts.layout & " " & $opts.alpha & " progressive=" & $opts.progressive
    tables = callerTables(opts)
    pic = JpegPicture(
      width: w, height: h, output: output, channels: 4, pixels: rows.topDown
    )
  var
    refOpts = opts
    packed = opts
    expected, got, tile, refTile: seq[byte] = @[]
  refOpts.layout = jlRgb
  refOpts.stride = 0
  refOpts.bottomUp = false
  packed.stride = 0
  packed.bottomUp = false
  doAssert encodeJpeg(rgb, w, h, expected, refOpts) == jsOk, label
  doAssert encodeJpeg(rows.topDown, w, h, got, packed) == jsOk, label
  doAssert got == expected, "packed compositing " & label
  got.setLen(0)
  doAssert encodeJpeg(enc, rows.bottomUp, w, h, got, opts) == jsOk, label
  doAssert got == expected, "strided bottom-up compositing " & label
  got.setLen(0)
  doAssert encodeJpeg(pic, got, opts) == jsOk, label
  doAssert got == expected, "picture compositing " & label
  doAssert writeJpeg(path, rows.bottomUp, w, h, opts) == jsOk, label
  doAssert readFile(path) == cast[string](expected), "file from pixels " & label
  doAssert writeJpeg(path, pic, opts) == jsOk, label
  doAssert readFile(path) == cast[string](expected), "file from picture " & label
  doAssert encodeJpeg(enc, rgb, w, h, tables, refTile, refOpts) == jsOk, label
  doAssert encodeJpeg(enc, rows.bottomUp, w, h, tables, tile, opts) == jsOk, label
  doAssert tile == refTile, "caller-table compositing " & label

block alphaWrites:
  let
    dir = createTempDir("tjpegrows-alpha", "")
    path = dir / "alpha.jpg"
  defer:
    removeDir(dir)
  var enc: JpegEncoder
  for (layout, output) in [(jlRgba, joRgba), (jlBgra, joBgra)]:
    for mode in [jaStraight, jaPremultiplied]:
      const w = 19
      const h = 17
      const background = [17'u8, 80, 230]
      var rows = storedRows(w, h, 5, layout, 0, 42)
      var rgb: array[3 * w * h, byte]
      for y in 0 ..< h:
        for x in 0 ..< w:
          let
            at = (y * w + x) * 4
            stored = (h - 1 - y) * rows.stride + x * 4
            alpha =
              if y mod 2 == 1:
                255
              elif x == w - 1:
                0
              else:
                x * 13 + 1
          rows.topDown[at + 3] = byte(alpha)
          for j in 0 .. 2:
            let
              channel =
                if layout == jlBgra:
                  2 - j
                else:
                  j
              sample = int(rows.topDown[at + channel])
              uncovered = int(background[j]) * (255 - alpha)
            rgb[3 * (y * w + x) + j] = byte(
              if mode == jaStraight:
                (sample * alpha + uncovered + 127) div 255
              elif alpha == 0:
                int(background[j])
              else:
                min(255, sample + (uncovered + 127) div 255)
            )
          for k in 0 .. 3:
            rows.bottomUp[stored + k] = rows.topDown[at + k]
      for progressive in [false, true]:
        for sharedTables in [false, true]:
          let opts = JpegEncodeOptions(
            layout: layout,
            quality: 100,
            alpha: mode,
            background: background,
            stride: rows.stride,
            bottomUp: true,
            progressive: progressive,
            sharedTables: sharedTables,
          )
          checkAlphaWrites(rows, rgb, output, opts, enc, path)

block ignoredAlphaOptions:
  var enc: JpegEncoder
  for layout in JpegLayout:
    let rows = storedRows(19, 17, 5, layout, 0, 51)
    var
      opts = JpegEncodeOptions(layout: layout, stride: rows.stride, bottomUp: true)
      expected, got: seq[byte] = @[]
    doAssert encodeJpeg(enc, rows.bottomUp, 19, 17, expected, opts) == jsOk
    opts.background = [0, 0, 128]
    doAssert encodeJpeg(enc, rows.bottomUp, 19, 17, got, opts) == jsOk
    doAssert got == expected, "background alone " & $layout
    if layout notin {jlRgba, jlBgra}:
      for mode in [jaStraight, jaPremultiplied]:
        opts.alpha = mode
        got.setLen(0)
        doAssert encodeJpeg(enc, rows.bottomUp, 19, 17, got, opts) == jsOk
        doAssert got == expected, "alpha on a layout without it " & $layout
    else:
      var opaque = rows.bottomUp
      for y in 0 ..< 17:
        for x in 0 ..< 19:
          opaque[y * rows.stride + 4 * x + 3] = 255
      expected.setLen(0)
      doAssert encodeJpeg(enc, opaque, 19, 17, expected, opts) == jsOk
      for mode in [jaStraight, jaPremultiplied]:
        opts.alpha = mode
        got.setLen(0)
        doAssert encodeJpeg(enc, opaque, 19, 17, got, opts) == jsOk
        doAssert got == expected, "opaque rows with zero padding " & $layout

block missingMcuBackground:
  var source: seq[byte] = @[]
  let stored = JpegEncodeOptions(colour: jcRgb, quality: 100, restartInterval: 1)
  doAssert encodeJpeg(newSeq[byte](16 * 8 * 3), 16, 8, source, stored) == jsOk
  for i in 2 ..< source.high:
    if source[i] == 255 and source[i + 1] == 0xd0:
      source.setLen(i + 2)
      break
  for output in [joRgba, joBgra]:
    let pic = decodeJpeg(source, JpegOptions(output: output))
    doAssert pic.status == jsTruncated and pic.pixels[3] == 255 and pic.pixels[^1] == 0,
      "fixture must have one good and one missing MCU"
    var opts = stored
    var discarded, blended: seq[byte] = @[]
    doAssert encodeJpeg(pic, discarded, opts) == jsOk
    opts.alpha = jaStraight
    doAssert encodeJpeg(pic, blended, opts) == jsOk
    let
      black = decodeJpeg(discarded)
      white = decodeJpeg(blended)
    doAssert black.ok and black.pixels[^3 .. ^1] == @[0'u8, 0, 0]
    doAssert white.ok and white.pixels[^3 .. ^1] == @[255'u8, 255, 255],
      "missing MCU must take the default background"
    doAssert white.pixels[0 .. 2] == @[0'u8, 0, 0], "good MCU must keep its colour"
