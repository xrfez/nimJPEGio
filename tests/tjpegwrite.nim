## Bypassed the successful plan check, forced RGB, skipped chroma reduction
## and used horizontal pairs for 4:2:0. Included JFIF and DQT in tiles,
## shared the wrong DHT and accepted unsupported tables.
## Removed size, stride, buffer, workspace and colour checks. Dropped JFIF and
## restarts, read packed rows instead of the stride, repeated the first row at
## the bottom edge, cleared the destination, and reused stale quantisation steps.
## Forced standard tables for optimised output and changed the count pass restart interval.
## Shifted the input by 126, treated RGBA as RGB, removed the packed stride
## default and wrote chroma tables for grey.
## Averaged repeated pixel rows below the picture in 4:2:0 and removed the limit
## on source rows per MCU. Truncated the libjpeg reference to 351 cases.
## Copied each component's block store in planScan's pairs loop.
## Removing the workspace capacity check fails the i386 compile of this file.
## Restored the RGB and CMYK refusal, admitted YCCK, wrote JFIF in place of
## Adobe and changed the Adobe transform. Forced RGB conversion, skipped
## copying CMYK, used a second table slot, forced each CMYK polarity and
## inverted abbreviated CMYK under jiAuto. Took a longer packed buffer. Counted only three CMYK
## blocks per MCU in the output reserve.
## Removed each of the three bounds in transformRow and read one sample too far.
## Removed, one at a time, the quality check in planEncoding, in the picture call
## and in writeJpegTables, made qualityStatus always accept, and made it refuse
## negative values too.

import std/[assertions, os, osproc, random, strutils, tempfiles]
import nimJPEGio
import nimJPEGio/encoder {.all.}
import nimJPEGio/[fdct, quant, scanwriter]
import utils/encreference

const
  Layouts = [jlGrey, jlRgb, jlRgba]
  Channels = [1, 3, 4, 4, 3, 4]
  Sizes = [(1, 1), (7, 5), (8, 8), (16, 16), (17, 9), (35, 19), (256, 256)]

proc raster(w, h: int, layout: JpegLayout): seq[byte] =
  # Continuous ramps with different slopes in each channel. Alpha varies independently.
  result = newSeq[byte](w * h * Channels[ord(layout)])
  for y in 0 ..< h:
    for x in 0 ..< w:
      let
        r = 32 + abs((x * 4 + y * 2) mod 320 - 160)
        g = 24 + abs((x + y * 3) mod 384 - 192)
        b = 48 + abs((x * 2 + y) mod 288 - 144)
        start = (y * w + x) * Channels[ord(layout)]
      result[start] = byte(r)
      if layout != jlGrey:
        result[start + 1] = byte(g)
        result[start + 2] = byte(b)
        if layout in {jlRgba, jlBgra}:
          result[start + 3] = byte((x + y) mod 256)
        elif layout == jlCmyk:
          result[start + 3] = byte((x * 3 + y * 5 + 17) mod 256)

proc encoded(pixels: openArray[byte], w, h: int, opts: JpegEncodeOptions): seq[byte] =
  result = @[]
  doAssert encodeJpeg(pixels, w, h, result, opts) == jsOk, "valid input refused"

proc picture(data: openArray[byte], w, h: int, opts: JpegEncodeOptions): seq[byte] =
  let
    header = peekJpeg(data)
    info = header.info
    grey = opts.layout == jlGrey
    hs = if grey or opts.subsampling == jss444: 1 else: 2
    vs = if grey or opts.subsampling != jss420: 1 else: 2
  doAssert header.ok and info.width == w and info.height == h, "size"
  doAssert info.jfif and not info.progressive and info.precision == 8, "baseline JFIF"
  doAssert info.colour == (if grey: jcGrey else: jcYCbCr), "stored colour"
  doAssert info.restartInterval == clamp(opts.restartInterval, 0, 65535),
    "restart interval"
  doAssert info.components == (if grey: 1 else: 3)
  doAssert info.hSamp[0] == hs and info.vSamp[0] == vs, "sampling"
  for c in 1 ..< info.components:
    doAssert info.hSamp[c] == 1 and info.vSamp[c] == 1, "chroma sampling"
  let output = JpegOptions(output: (if grey: joGrey else: joRgb))
  result = newSeq[byte](w * h * info.components)
  let decoded = decodeJpeg(data, result, output)
  doAssert decoded.status == jsOk and decoded.mcus == decoded.mcusTotal,
    "incomplete scan"
  doAssert decoded.written == result.len

proc checkError(src, decoded: openArray[byte], layout: JpegLayout, limit: int) =
  let n = Channels[ord(layout)]
  var total = 0
  for i, value in decoded:
    let j =
      if n == 4:
        i + i div 3
      else:
        i
    total += abs(int(value) - int(src[j]))
  doAssert total <= limit * decoded.len,
    "mean absolute error " & $total & "/" & $decoded.len

proc refused(
    w, h, stride: int, expected: JpegStatus, layout = jlRgb, colour = jcDefault
) =
  let
    pixels = [1'u8, 2, 3, 4, 5, 6]
    opts = JpegEncodeOptions(
      layout: layout, colour: colour, stride: stride, huffman: jhStandard
    )
    prefix = @[7'u8, 8]
  var
    enc: JpegEncoder
    dst = prefix
  doAssert encodeJpeg(enc, pixels, w, h, dst, opts) == expected, "expected " & $expected
  doAssert dst == prefix, "refusal changed dst"
  doAssert encodeJpeg(pixels, w, h, dst, opts) == expected and dst == prefix

block invalidInput:
  for side in [0, -1, low(int)]:
    refused(side, 1, 0, jsBadSize)
    refused(1, side, 0, jsBadSize)
  for side in [65536, high(int)]:
    refused(side, 1, 0, jsTooLarge)
    refused(1, side, 0, jsTooLarge)
  for stride in [2, -1, low(int)]:
    refused(1, 2, stride, jsBadSize)
  refused(3, 1, 0, jsBufferSize)
  refused(1, 2, 4, jsBufferSize)
  refused(1, 3, high(int), jsBufferSize)
  refused(1, high(int), high(int), jsTooLarge)
  refused(65536, 1, 0, jsTooLarge, jlCmyk)
  refused(2, 1, 7, jsBadSize, jlCmyk)
  refused(2, 1, 5, jsBadSize, jlBgr)
  refused(2, 1, 7, jsBadSize, jlBgra)
  refused(2, 1, 0, jsBufferSize, jlCmyk)
  refused(1, 2, high(int), jsBufferSize, jlCmyk)
  for layout in JpegLayout:
    for colour in JpegColour:
      let allowed =
        case layout
        of jlGrey:
          {jcGrey, jcDefault}
        of jlRgb, jlRgba, jlBgr, jlBgra:
          {jcYCbCr, jcRgb, jcDefault}
        of jlCmyk:
          {jcCmyk, jcYcck, jcDefault}
      if colour notin allowed:
        refused(1, 1, 0, jsBadColour, layout, colour)

proc refusedLength(enc: var JpegEncoder, length, w, h: int, opts: JpegEncodeOptions) =
  let
    pixels = newSeq[byte](length)
    prefix = @[7'u8, 8]
    what = $length & " bytes taken as " & $opts.layout
  var dst = prefix
  doAssert encodeJpeg(enc, pixels, w, h, dst, opts) == jsBufferSize, what
  doAssert encodeJpeg(pixels, w, h, dst, opts) == jsBufferSize, what
  doAssert dst == prefix, "refusal changed dst"
  # The directory does not exist, so opening the file would raise.
  doAssert writeJpeg("no-such-directory/a.jpg", pixels, w, h, opts) == jsBufferSize,
    what

block exactLength:
  const
    w = 5
    h = 3
  var
    enc: JpegEncoder
    skewed: seq[byte] = @[]
  doAssert encodeJpeg(raster(w, h, jlRgba), w, h, skewed) == jsBufferSize and
    skewed.len == 0, "RGBA taken as RGB"
  for layout in JpegLayout:
    let
      n = Channels[ord(layout)]
      pixels = raster(w, h, layout)
    var opts = JpegEncodeOptions(layout: layout)
    for length in [pixels.len - 1, pixels.len + 1, pixels.len + w * n]:
      refusedLength(enc, length, w, h, opts)
    for other in Channels:
      if other != n:
        refusedLength(enc, w * h * other, w, h, opts)
    let expected = encoded(pixels, w, h, opts)
    opts.stride = w * n
    doAssert encoded(pixels & @[1'u8], w, h, opts) == expected, "longer with a stride"

when sizeof(int) == 4:
  static:
    var dst: seq[byte] = @[]
    doAssert encodeJpeg([], 65535, 65535, dst) == jsTooLarge, "workspace exceeds int"
    # The reserve for four full-size components exceeds int32 at this size.
    let cmyk = JpegEncodeOptions(layout: jlCmyk)
    doAssert encodeJpeg([], 9000, 9000, dst, cmyk) == jsTooLarge,
      "CMYK output reserve exceeds int"
else:
  block check32BitWorkspace:
    # `nim check` evaluates the 32-bit assertion without a 32-bit C toolchain.
    let command =
      quoteShell(getCurrentCompilerExe()) &
      " check --cpu:i386 --hints:off --warnings:off " & quoteShell(currentSourcePath())
    let (output, code) = execCmdEx(command)
    doAssert code == 0, "32-bit workspace check failed\n" & output

block blockRows:
  # No picture reaches a refusal, so the routine is called itself. The rows end with
  # the last sample of the last block: -d:jpegChecked reports a read beyond them.
  const
    Across = 3
    Stride = 8 * Across
    Lines = 16
    Last = Stride * (Lines - 8)
  let q = initQuantiser(scaleQuantTable(AnnexKLumaQuant, 90))
  var
    rng = initRand(7)
    rows = newSeq[byte](Stride * Lines)
  for sample in rows.mitems:
    sample = byte(rng.rand(255))

  for start in [0, Last]:
    var blocks: array[Across, QuantizedBlock]
    transformRow(rows, Stride, start, q, blocks)
    for i in 0 ..< Across:
      var
        samples: array[64, int32]
        expected: QuantizedBlock
      for k in 0 ..< 64:
        samples[k] = int32(rows[start + k div 8 * Stride + 8 * i + k mod 8]) - 128
      fdct(samples)
      q.quantise(samples, expected)
      doAssert blocks[i] == expected, "block " & $i & " from " & $start

  proc checkRefusal(reason: string, length, stride, start, count: int) =
    var
      blocks = newSeq[QuantizedBlock](count)
      refused = false
    for b in blocks.mitems:
      b[0] = 77
    let untouched = blocks
    try:
      transformRow(rows.toOpenArray(0, length - 1), stride, start, q, blocks)
    except IndexDefect:
      refused = true
    doAssert refused, reason & " accepted"
    doAssert blocks == untouched, reason & " wrote a block"

  checkRefusal("rows one sample short", rows.len - 1, Stride, Last, Across)
  checkRefusal("start one sample late", rows.len, Stride, Last + 1, Across)
  checkRefusal("start past the rows", rows.len, Stride, rows.len + 1, Across)
  checkRefusal("negative start", rows.len, Stride, -1, Across)
  checkRefusal("block past the last", rows.len, Stride, 0, Across + 1)
  checkRefusal("part of a block", rows.len, Stride - 1, 0, Across)
  checkRefusal("oversized stride", rows.len, high(int), 0, 1)

block defaults:
  let
    pixels = raster(35, 19, jlRgb)
    standard = encoded(pixels, 35, 19, JpegEncodeOptions(huffman: jhStandard))
    optimised = encoded(pixels, 35, 19, JpegEncodeOptions(huffman: jhOptimised))
  var
    enc: JpegEncoder
    dst: seq[byte] = @[]
  doAssert optimised.len < standard.len, "expected smaller optimised tables"
  doAssert encodeJpeg(pixels, 35, 19, dst) == jsOk and dst == optimised
  dst.setLen(0)
  doAssert encodeJpeg(enc, pixels, 35, 19, dst) == jsOk and dst == optimised

block roundTrips:
  # Maximum mean absolute error per retained sample on the ramps, by quality.
  for (quality, limit) in [(1, 40), (30, 12), (75, 6), (95, 3), (100, 2)]:
    for layout in Layouts:
      for (w, h) in Sizes:
        let pixels = raster(w, h, layout)
        for sub in JpegSubsampling:
          let
            opts = JpegEncodeOptions(
              layout: layout,
              quality: quality,
              subsampling: sub,
              restartInterval: 3,
              huffman: jhStandard,
            )
            data = encoded(pixels, w, h, opts)
            decoded = picture(data, w, h, opts)
          checkError(pixels, decoded, layout, limit)
          var opt = opts
          opt.huffman = jhOptimised
          let compact = encoded(pixels, w, h, opt)
          doAssert compact.len <= data.len, "optimised stream grew"
          doAssert picture(compact, w, h, opt) == decoded,
            "Huffman choice changed pixels"

block flat:
  const colour = [70'u8, 135, 202]
  var pixels: seq[byte] = @[]
  for i in 0 ..< 17 * 9:
    pixels.add colour
  for mode in JpegHuffman:
    let opts = JpegEncodeOptions(quality: 100, huffman: mode)
    let decoded = picture(encoded(pixels, 17, 9, opts), 17, 9, opts)
    for i, v in decoded:
      doAssert abs(int(v) - int(pixels[i])) <= 1, "flat colour"

block tile:
  for layout in Layouts:
    let
      n = Channels[ord(layout)]
      src = raster(27, 20, layout)
      start = (27 * 3 + 5) * n
      last = start + (27 * 8 + 17) * n - 1
    var packed: seq[byte] = @[]
    for y in 0 ..< 9:
      let pos = start + 27 * n * y
      packed.add src.toOpenArray(pos, pos + 17 * n - 1)
    var opts = JpegEncodeOptions(layout: layout, huffman: jhStandard)
    let expected = encoded(packed, 17, 9, opts)
    opts.stride = 27 * n
    doAssert encoded(src.toOpenArray(start, last), 17, 9, opts) == expected,
      "tile stride"
    var dst = src
    doAssert encodeJpeg(dst.toOpenArray(start, last), 17, 9, dst, opts) == jsOk
    doAssert dst == src & expected, "aliased append"

block reuse:
  var
    rng = initRand(415)
    enc: JpegEncoder
    dst: seq[byte] = @[]
    models: set[JpegColour]
  for i in 0 ..< 200:
    let
      w = rng.rand(1 .. 80)
      h = rng.rand(1 .. 80)
      layout = rng.sample([jlGrey, jlRgb, jlRgba, jlCmyk])
      colour =
        case layout
        of jlGrey:
          jcDefault
        of jlRgb, jlRgba, jlBgr, jlBgra:
          rng.sample([jcDefault, jcRgb])
        of jlCmyk:
          rng.sample([jcDefault, jcCmyk])
      opts = JpegEncodeOptions(
        layout: layout,
        colour: colour,
        quality: rng.rand(1 .. 100),
        subsampling: rng.sample([jss420, jss422, jss444]),
        huffman: rng.sample([jhStandard, jhOptimised]),
        restartInterval: rng.sample([low(int), 1, 5, high(int)]),
      )
      pixels = raster(w, h, layout)
      expected = encoded(pixels, w, h, opts)
    dst.setLen(0)
    dst.add 99
    doAssert encodeJpeg(enc, pixels, w, h, dst, opts) == jsOk
    doAssert dst == @[99'u8] & expected, "reuse or append"
    let model = peekJpeg(expected).info.colour
    models.incl model
    if layout == jlCmyk:
      doAssert model == jcCmyk, "random CMYK model"
    elif colour == jcRgb:
      doAssert model == jcRgb, "random RGB model"
    else:
      discard picture(expected, w, h, opts)
  doAssert {jcRgb, jcCmyk} <= models, "missing stored RGB or CMYK in encoder reuse"

block greyTables:
  # The 1x1 fixture starts with one grey sample of 23.
  const expected = staticRead("data/jpeg/grey_1x1_q75.jpg")
  let opts = JpegEncodeOptions(layout: jlGrey, colour: jcGrey, huffman: jhStandard)
  doAssert encoded([23'u8], 1, 1, opts) == expected.toOpenArrayByte(0, expected.high),
    "libjpeg grey tables"

block libjpeg:
  # RGB input of the 7x5 fixtures in data/jpeg/make.py (seed 12).
  const samples = [
    3'u8, 0, 254, 46, 9, 236, 77, 0, 214, 126, 3, 213, 178, 2, 227, 219, 0, 231, 243, 9,
    244, 0, 65, 240, 35, 61, 220, 74, 69, 198, 117, 67, 196, 168, 72, 187, 202, 51, 193,
    255, 67, 221, 0, 128, 239, 33, 136, 218, 77, 132, 185, 134, 132, 148, 180, 116, 160,
    205, 131, 177, 255, 134, 218, 9, 198, 240, 45, 198, 217, 90, 179, 195, 138, 181,
    149, 179, 187, 154, 211, 201, 187, 255, 188, 208, 0, 250, 239, 41, 254, 230, 91,
    255, 208, 120, 243, 187, 171, 244, 191, 200, 250, 213, 255, 244, 226,
  ]
  const fixtures = [
    staticRead("data/jpeg/ycc420_7x5_q75.jpg"),
    staticRead("data/jpeg/ycc422_7x5_q75.jpg"),
    staticRead("data/jpeg/ycc444_7x5_q75.jpg"),
  ]
  for sub, expected in fixtures:
    let opts = JpegEncodeOptions(subsampling: JpegSubsampling(sub), huffman: jhStandard)
    let data = encoded(samples, 7, 5, opts)
    doAssert data == expected.toOpenArrayByte(0, expected.high),
      "libjpeg " & $opts.subsampling

block libjpegReference:
  const reference = staticRead("data/enc/reference.txt")
  let cases = reference.strip.splitLines
  doAssert cases.len == 528, "expected 528 libjpeg references, got " & $cases.len
  var
    enc: JpegEncoder
    reused: seq[byte] = @[]
  for line in cases:
    let
      fields = line.splitWhitespace
      w = parseInt(fields[0])
      h = parseInt(fields[1])
      (layout, colour) = referenceModel(fields[2])
      opts = JpegEncodeOptions(
        layout: layout,
        colour: colour,
        quality: parseInt(fields[4]),
        subsampling: parseEnum[JpegSubsampling]("jss" & fields[5]),
        huffman: parseEnum[JpegHuffman]("jh" & fields[6]),
        restartInterval: parseInt(fields[7]),
      )
      pixels = referencePixels(
        w, h, Channels[ord(opts.layout)], parseEnum[ReferencePattern](fields[3])
      )
      data = encoded(pixels, w, h, opts)
      digest = fnv1a(data).toHex.toLowerAscii
    doAssert data.len == parseInt(fields[8]) and digest == fields[9],
      "differs from libjpeg: " & line & " (got " & $data.len & " " & digest & ")"
    reused.setLen(0)
    doAssert encodeJpeg(enc, pixels, w, h, reused, opts) == jsOk and reused == data,
      line

block alphaAndClamps:
  let
    rgb = raster(17, 9, jlRgb)
    rgba = raster(17, 9, jlRgba)
  for quality in [low(int), high(int)]:
    let
      opts = JpegEncodeOptions(huffman: jhStandard, quality: quality, layout: jlRgba)
      packed = JpegEncodeOptions(
        huffman: jhStandard, quality: clamp(quality, 1, 100), colour: jcYCbCr
      )
    doAssert encoded(rgb, 17, 9, packed) == encoded(rgba, 17, 9, opts),
      "alpha or quality"

block optimisedBars:
  const
    bars = [
      [255'u8, 255, 255],
      [255'u8, 255, 0],
      [0'u8, 255, 255],
      [0'u8, 255, 0],
      [255'u8, 0, 255],
      [255'u8, 0, 0],
      [0'u8, 0, 255],
      [0'u8, 0, 0],
    ]
    expected = staticRead("data/jpeg/ycc420_64x48_opt.jpg")
  var pixels: seq[byte] = @[]
  for y in 0 ..< 48:
    for x in 0 ..< 64:
      pixels.add bars[x div 8]
  let data = encoded(pixels, 64, 48, JpegEncodeOptions(quality: 85))
  doAssert data == expected.toOpenArrayByte(0, expected.high), "optimised libjpeg bars"

proc checkQualityRefused(opts: JpegEncodeOptions, note: string) =
  ## Every call that takes options, with arguments that are otherwise good.
  const Kept = @[7'u8, 8]
  let pixels = newSeq[byte](3)
  var
    enc: JpegEncoder
    tables: JpegTables
    stream: seq[byte]
    dst = Kept
  doAssert writeJpegTables(JpegEncodeOptions(), stream) == jsOk
  doAssert readJpegTables(stream, tables) == jsOk
  let photo = JpegPicture(
    status: jsOk, output: joRgb, width: 1, height: 1, channels: 3, pixels: pixels
  )
  template refuses(call: untyped) =
    let status = call
    doAssert status == jsBadQuality, note & ": " & astToStr(call) & " gave " & $status
    doAssert dst == Kept, note & ": " & astToStr(call) & " changed dst"

  refuses encodeJpeg(pixels, 1, 1, dst, opts)
  refuses encodeJpeg(enc, pixels, 1, 1, dst, opts)
  refuses encodeJpeg(enc, pixels, 1, 1, tables, dst, opts)
  refuses encodeJpeg(photo, dst, opts)
  refuses writeJpegTables(opts, dst)
  let dir = createTempDir("jpegquality", "")
  try:
    let
      existing = dir / "existing.jpg"
      missing = dir / "missing.jpg"
    writeFile(existing, "old")
    for path in [existing, missing]:
      refuses writeJpeg(path, pixels, 1, 1, opts)
      refuses writeJpeg(path, photo, opts)
    doAssert readFile(existing) == "old", note & ": existing file changed"
    doAssert not fileExists(missing), note & ": file created"
  finally:
    removeDir(dir)

block qualityZero:
  for progressive in [false, true]:
    for shared in [false, true]:
      checkQualityRefused(
        JpegEncodeOptions(quality: 0, progressive: progressive, sharedTables: shared),
        "progressive " & $progressive & ", shared " & $shared,
      )
  var unset: array[2, JpegEncodeOptions]
  checkQualityRefused(unset[1], "never set")

block qualityBeforeOtherChecks:
  # Each call has a second fault that alone gives another status.
  let opts = JpegEncodeOptions(quality: 0, colour: jcYcck)
  var
    enc: JpegEncoder
    dst: seq[byte]
  doAssert encodeJpeg(enc, [1'u8], 0, 0, dst, opts) == jsBadQuality, "pixels"
  doAssert encodeJpeg(enc, [1'u8], 0, 0, JpegTables(), dst, opts) == jsBadQuality,
    "caller tables"
  doAssert encodeJpeg(JpegPicture(output: joStored, channels: 3), dst, opts) ==
    jsBadQuality, "picture"
  doAssert writeJpegTables(opts, dst) == jsBadQuality, "tables"
  doAssert dst.len == 0

block qualityClamps:
  let pixels = raster(17, 9, jlRgb)
  for (given, used) in [(1, 1), (-1, 1), (101, 100)]:
    let
      a = JpegEncodeOptions(quality: given)
      b = JpegEncodeOptions(quality: used)
    doAssert encoded(pixels, 17, 9, a) == encoded(pixels, 17, 9, b), $given

proc headerMarkers(data: openArray[byte]): set[byte] =
  doAssert data[0] == 0xff and data[1] == 0xd8
  var pos = 2
  while pos < data.len:
    doAssert data[pos] == 0xff
    let marker = data[pos + 1]
    result.incl marker
    if marker in {0xda'u8, 0xd9}:
      break
    pos += 2 + int(data[pos + 2]) * 256 + int(data[pos + 3])

block shared:
  var enc: JpegEncoder
  for mode in JpegHuffman:
    for layout in Layouts:
      for sub in JpegSubsampling:
        var
          opts = JpegEncodeOptions(
            layout: layout,
            subsampling: sub,
            quality: 87,
            huffman: mode,
            restartInterval: 2,
            sharedTables: true,
          )
          tag = @[9'u8]
          tables: JpegTables
        doAssert writeJpegTables(opts, tag) == jsOk and tag[0] == 9
        let markers = headerMarkers(tag.toOpenArray(1, tag.high))
        doAssert 0xdb'u8 in markers and (0xc4'u8 in markers) == (mode == jhStandard)
        doAssert readJpegTables(tag.toOpenArray(1, tag.high), tables) == jsOk
        for (w, h) in [(1, 1), (35, 19)]:
          let pixels = raster(w, h, layout)
          var tile: seq[byte] = @[]
          doAssert encodeJpeg(enc, pixels, w, h, tile, opts) == jsOk
          doAssert tile == encoded(pixels, w, h, opts)
          let headers = headerMarkers(tile)
          doAssert 0xdb'u8 notin headers and 0xe0'u8 notin headers,
            "tile has DQT or JFIF"
          doAssert (0xc4'u8 in headers) == (mode == jhOptimised), "tile DHT"
          doAssert 0xdd'u8 in headers and 0xc0'u8 in headers and 0xda'u8 in headers
          opts.sharedTables = false
          let complete = picture(encoded(pixels, w, h, opts), w, h, opts)
          opts.sharedTables = true
          var decoded = newSeq[byte](complete.len)
          let output = JpegOptions(output: (if layout == jlGrey: joGrey else: joRgb))
          let r = decodeJpeg(tile, tables, decoded, output)
          doAssert r.ok and r.mcus == r.mcusTotal and decoded == complete, "tile pixels"

block refusedTables:
  let opts = JpegEncodeOptions(layout: jlGrey, colour: jcYCbCr)
  var dst = @[3'u8]
  doAssert writeJpegTables(opts, dst) == jsBadColour and dst == @[3'u8],
    "refused tables colour " & $opts.colour

proc checkStored(
    data: openArray[byte],
    tables: JpegTables,
    pixels: openArray[byte],
    w, h: int,
    opts: JpegEncodeOptions,
) =
  let
    cmyk = opts.layout == jlCmyk
    colour = if cmyk: jcCmyk else: jcRgb
    ids =
      if cmyk:
        [67, 77, 89, 75]
      else:
        [82, 71, 66, 0]
    factors =
      if cmyk:
        [1, 1, 1, 1]
      else:
        [1, 1, 1, 0]
    channels = if cmyk: 4 else: 3
    adobe = not opts.sharedTables
    header = peekJpeg(data)
    info = header.info
  doAssert header.ok and info.width == w and info.height == h, "stored dimensions"
  doAssert info.colour == colour and info.ids == ids and info.components == channels,
    "stored colour or component ids"
  doAssert info.hSamp == factors and info.vSamp == factors, "stored sampling"
  doAssert not info.jfif and info.adobe == adobe and info.adobeTransform == 0,
    "stored Adobe marker"
  # With jiNo and APP14 the reader still reports inverted. joStored returns
  # the raw samples, so they are ink amounts in this case.
  doAssert info.inverted == (cmyk and adobe), "marker-based inversion"
  doAssert info.restartInterval == opts.restartInterval, "stored restart interval"
  var decoded = newSeq[byte](w * h * channels)
  let r = decodeJpeg(data, tables, decoded, JpegOptions(output: joStored))
  doAssert r.ok and r.written == decoded.len and r.mcus == r.mcusTotal,
    "incomplete stored scan"
  let
    invert = cmyk and (opts.inverted == jiYes or (opts.inverted == jiAuto and adobe))
    inputChannels = Channels[ord(opts.layout)]
  for i, sample in decoded:
    let
      pixel = i div channels
      source = (pixel div w) * opts.stride + (pixel mod w) * inputChannels
      value = int(pixels[source + i mod channels])
      expected =
        if invert:
          255 - value
        else:
          value
    doAssert abs(int(sample) - expected) <= 2,
      "stored sample at " & $i & " for " & $opts

block storedModels:
  const
    w = 17
    h = 9
    quality = 100
  var enc: JpegEncoder
  for (layout, colour) in [
    (jlRgb, jcRgb), (jlRgba, jcRgb), (jlCmyk, jcCmyk), (jlCmyk, jcDefault)
  ]:
    let
      n = Channels[ord(layout)]
      stride = (w + 3) * n
      pixels = raster(w + 3, h, layout)[0 ..< (h - 1) * stride + w * n]
    for mode in JpegHuffman:
      let grey = JpegEncodeOptions(layout: jlGrey, quality: quality, huffman: mode)
      var greyTag: seq[byte] = @[]
      doAssert writeJpegTables(grey, greyTag) == jsOk
      for shared in [false, true]:
        for inverted in JpegInverted:
          let opts = JpegEncodeOptions(
            layout: layout,
            colour: colour,
            stride: stride,
            quality: quality,
            huffman: mode,
            sharedTables: shared,
            inverted: inverted,
            restartInterval: 2,
          )
          var
            dst: seq[byte] = @[]
            tag: seq[byte] = @[]
            tables: JpegTables
          doAssert encodeJpeg(enc, pixels, w, h, dst, opts) == jsOk,
            "stored model refused: " & $opts
          doAssert dst == encoded(pixels, w, h, opts), "stored model reuse"
          doAssert writeJpegTables(opts, tag) == jsOk, "stored tables refused"
          doAssert tag == greyTag, "stored models use only table zero"
          if shared:
            doAssert readJpegTables(tag, tables) == jsOk
            let headers = headerMarkers(dst)
            doAssert headers * {0xdb'u8, 0xe0, 0xee} == {}, "tile has DQT or APP marker"
            doAssert (0xc4'u8 in headers) == (mode == jhOptimised), "stored tile DHT"
          checkStored(dst, tables, pixels, w, h, opts)
          # Reuse across CMYK, grey, then CMYK again, retaining the fourth plane.
          if layout == jlCmyk:
            let flat = [48'u8]
            dst.setLen(0)
            doAssert encodeJpeg(enc, flat, 1, 1, dst, grey) == jsOk
            doAssert dst == encoded(flat, 1, 1, grey), "grey after CMYK"

# The peak comes from Nim's allocator, which -d:useMalloc (the sanitizer build)
# replaces. It is the whole run's: an earlier block using more than these pixels
# would hide a copy.
when declared(getMaxMem):
  block encoderWorkspace:
    # 4000x3000 RGB 4:2:0. pairs used to copy the luma block store on top of this.
    const
      width = 4000
      height = 3000
      margin = 4 * 1024 * 1024
    let
      pixels = newSeq[byte](width * height * 3)
      before = getMaxMem()
    var
      dst: seq[byte] = @[]
      enc: JpegEncoder
    doAssert encodeJpeg(pixels, width, height, dst) == jsOk
    dst.setLen(0)
    doAssert encodeJpeg(enc, pixels, width, height, dst) == jsOk
    let
      cols = 16
      lines = 16
      across = (width + cols - 1) div cols
      down = (height + lines - 1) div lines
      blocks = across * down * (cols * lines div 64 + 3 - 1)
      # Two bytes per coefficient, plus one MCU row of component rows.
      workspace = blocks * 128 + across * cols * lines * 3 + sizeof(JpegEncoder)
      taken = getMaxMem() - before
    doAssert taken <= workspace + margin,
      "encode used " & $taken & ", workspace " & $workspace & " plus " & $margin
