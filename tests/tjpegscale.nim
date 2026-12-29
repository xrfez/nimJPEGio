## Scaled decoding across sequential and progressive scans, damage, reuse and limits.
## Seen to fail with the scaled geometry and transform dispatch bypassed, the
## output size checks removed, and the source-block, sample, coefficient-store
## and scan limits bypassed one at a time. Removing the short-buffer check,
## damage filling, guarded interpolation or coefficient clearing also fails.
## Filtering chroma at 1/8 fails the libjpeg reference and, on whole and damaged
## streams, the comparisons with `fancy` off; a shortened `scaled.txt` fails too.
## Shortening the full-size row view or bypassing its row, width, plane or
## destination bounds fails the full-size row checks. Each bound of the kinds that
## enlarge a row, of the plane's geometry and of the guarded rows left out, one at a
## time, fails the checks of enlarged rows.
## The guard of a repeated row's MCU height (`mcuH` below 1 in `upsampleRow`) left out
## fails the checks at heights 0 and -8: a division by zero, and row 0 written anyway.
## A default `maxSamples` of 2^26 or 2^29, a default `maxSourceBlocks` of 2^20 and
## each of the three fields of `uploadLimits` left out fail the checks of the constant.

import std/[algorithm, assertions, importutils, os, sequtils, strutils]
import nimJPEGio
import nimJPEGio/[decoderstate, layout, upsampling]
import nimJPEGio/decoder {.all.}
import utils/jpegwrite

privateAccess(JpegDecoder)

const
  Fixtures = currentSourcePath().parentDir / "data" / "jpeg"
  Scales = [(jscFull, 1), (jscHalf, 2), (jscQuarter, 4), (jscEighth, 8)]
  Sentinel = 0xA5'u8
  Guard = 16

type Picture = tuple[res: JpegResult, pixels: seq[byte]]

proc fixture(name: string): seq[byte] =
  readFile(Fixtures / name & ".jpg").mapIt(byte(it))

proc guarded(size: int): seq[byte] =
  newSeqWith(size + Guard, Sentinel)

proc checkGuard(buf: openArray[byte], size: int) =
  for i in size ..< buf.len:
    doAssert buf[i] == Sentinel, "bytes beyond the picture were written"

block fullSizeRows:
  const
    Stride = 32
    Rows = 3
    Side = 8
  let c = Comp(
    stride: Stride,
    resident: PlaneRows(samples: RowBand(count: Rows)),
    cw: Stride,
    ch: Rows,
    side: Side,
  )
  let plane = toSeq(1'u8 .. byte(Stride * Rows))
  for y in [0, Rows - 1]:
    for w in [1, 7, 8, 9, Stride]:
      var dst = guarded(w)
      doAssert upsampleRow(
        c, plane, [], Side, w, y, KindCopy, dst.toOpenArray(0, w - 1)
      ), "valid full-size row"
      doAssert dst[0 ..< w] == plane[y * Stride ..< y * Stride + w],
        "full-size row samples"
      checkGuard(dst, w)

  proc checkRefusal(
      reason: string, c = c, plane = plane, w = 9, y = 0, dstLen = Stride + 2 * Side
  ) =
    var dst = guarded(dstLen)
    doAssert not upsampleRow(
      c, plane, [], Side, w, y, KindCopy, dst.toOpenArray(0, dstLen - 1)
    ), reason & " accepted"
    checkGuard(dst, 0)

  checkRefusal("row past the plane", y = Rows)
  checkRefusal("negative row", y = -1)
  checkRefusal("width past the stride", w = Stride + 1)
  checkRefusal("zero width", w = 0)
  checkRefusal("short plane", plane = plane[0 ..< ^1])
  checkRefusal("width past the destination", dstLen = 8)
  let hostile = Comp(
    stride: high(int),
    resident: PlaneRows(samples: RowBand(count: 2)),
    cw: Stride,
    ch: 2,
    side: Side,
  )
  checkRefusal("oversized plane geometry", c = hostile)

block enlargedRowBounds:
  const
    Stride = 16
    Rows = 16
    Side = 8
    Enlarging = [KindH2V1, KindH2V2, KindH1V2, KindRepeat]
  let c = Comp(
    h: 1,
    v: 1,
    stride: Stride,
    resident:
      PlaneRows(samples: RowBand(count: Rows), blocks: RowBand(count: Rows div Side)),
    cw: 12,
    ch: 12,
    side: Side,
    gridW: 2,
    gridH: 2,
  )
  let plane = newSeqWith(Stride * Rows, 7'u8)
  let xmap = newSeqWith(Stride, 3'i32)
  let blocks = newSeqWith(c.gridW * c.gridH, good)

  proc checkRow(
      name: string,
      kind: int,
      accepted: bool,
      c = c,
      plane = plane,
      xmap = xmap,
      w = 12,
      y = 0,
      dstLen = 24,
      mcuH = 2 * Side,
  ) =
    var dst = guarded(dstLen)
    doAssert upsampleRow(
      c, plane, xmap, mcuH, w, y, kind, dst.toOpenArray(0, dstLen - 1)
    ) == accepted, name & (if accepted: " refused" else: " accepted")
    checkGuard(dst, if accepted: dstLen else: 0)

  proc checkGuardedRow(
      name: string,
      kind: int,
      accepted: bool,
      plane = plane,
      blocks = blocks,
      y = 0,
      dstLen = 24,
  ) =
    var dst = guarded(dstLen)
    doAssert upsampleGuarded(c, plane, blocks, y, kind, dst.toOpenArray(0, dstLen - 1)) ==
      accepted, "guarded " & name & (if accepted: " refused" else: " accepted")
    checkGuard(dst, if accepted: dstLen else: 0)

  for kind in Enlarging:
    checkRow("row past the last", kind, accepted = true, y = 2 * Rows)
    checkRow("negative row", kind, accepted = false, y = -1)
    checkRow("short plane", kind, accepted = false, plane = plane[0 ..< ^1])

  # The geometry: one number out of place at a time.
  template refused(name: string, field: untyped, value: int) =
    block:
      var bad = c
      bad.field = value
      checkRow(name, KindCopy, accepted = false, c = bad)

  refused("no stride", stride, 0)
  refused("no visible column", cw, 0)
  refused("visible columns past the stride", cw, Stride + 1)
  refused("no visible row", ch, 0)
  block:
    var tall = c # a picture that goes on below the rows of its plane
    tall.ch = Rows + 1
    checkRow("last row in the plane", KindH2V1, accepted = true, c = tall, y = Rows - 1)
    checkRow("row below the plane", KindH2V1, accepted = false, c = tall, y = Rows)
  for side in [-8, 0, high(int)]:
    for kind in [KindCopy, KindRepeat]:
      var bad = c
      bad.side = side
      checkRow("block side " & $side, kind, accepted = false, c = bad, y = 5)

  for kind in [KindH2V1, KindH2V2]:
    var narrow = c
    narrow.cw = 2
    checkRow("component of 2 columns", kind, accepted = false, c = narrow)
    checkRow("exact destination", kind, accepted = true)
    checkRow("short destination", kind, accepted = false, dstLen = 23)
    checkGuardedRow("exact destination", kind, accepted = true)
    checkGuardedRow("short destination", kind, accepted = false, dstLen = 23)
  checkRow("exact destination", KindH1V2, accepted = true, dstLen = 12)
  checkRow("width past the stride", KindH1V2, accepted = false, w = Stride + 1)
  checkGuardedRow("exact destination", KindH1V2, accepted = true, dstLen = 12)
  checkGuardedRow("short destination", KindH1V2, accepted = false, dstLen = 11)
  checkGuardedRow("negative row", KindH2V1, accepted = false, y = -1)
  checkGuardedRow("short plane", KindH2V1, accepted = false, plane = plane[0 ..< ^1])
  checkGuardedRow(
    "short map of blocks", KindH2V1, accepted = false, blocks = blocks[0 .. 2]
  )

  checkRow("short map of columns", KindRepeat, accepted = false, xmap = xmap[0 .. 10])
  # An MCU below one pixel high has no row to repeat: 0 would divide by zero, and a
  # negative height would still write row 0.
  for mcuH in [0, -8]:
    checkRow("MCU height " & $mcuH, KindRepeat, accepted = false, mcuH = mcuH)
  # A column outside the plane's row leaves its sample alone.
  var dst = guarded(4)
  doAssert upsampleRow(
    c, plane, [0'i32, -1, Stride, Stride - 1], 2 * Side, 4, 0, KindRepeat, dst
  )
  doAssert dst[0 .. 3] == [7'u8, Sentinel, Sentinel, 7], "column outside the row"

proc decode(data: openArray[byte], info: JpegInfo, opts: JpegOptions): Picture =
  let size = outputSize(info, opts)
  result.pixels = guarded(size)
  result.res = decodeJpeg(data, result.pixels, opts)
  checkGuard(result.pixels, size)
  result.pixels.setLen(size)

func outcome(r: JpegResult): auto =
  (r.status, r.mcus, r.mcusTotal, r.info)

proc checkAverages(full, scaled: Picture, d, tolerance: int) =
  let w = full.res.info.width
  let h = full.res.info.height
  let sw = (w + d - 1) div d
  for y in 0 ..< h div d:
    for x in 0 ..< w div d:
      var sum = 0
      for sy in y * d ..< (y + 1) * d:
        for sx in x * d ..< (x + 1) * d:
          sum += int(full.pixels[sy * w + sx])
      let count = d * d
      let mean = (sum + count div 2) div count
      let diff = abs(int(scaled.pixels[y * sw + x]) - mean)
      doAssert diff <= tolerance, "box mean differs by " & $diff

block fixtures:
  var paths: seq[string]
  for path in walkFiles(Fixtures / "*.jpg"):
    paths.add path
  paths.sort()
  doAssert paths.len > 0
  for path in paths:
    let name = path.splitFile.name
    let data = fixture(name)
    let header = peekJpeg(data)
    doAssert header.ok, name
    let full = decode(data, header.info, JpegOptions(output: joStored))
    for (scale, d) in Scales:
      let opts = JpegOptions(output: joStored, scale: scale)
      doAssert peekJpeg(data, opts) == header, "scaled peek: " & name
      let scaled = decode(data, header.info, opts)
      doAssert scaled.res.outcome == full.res.outcome,
        "fixture outcome: " & name & " " & $scale
      let w = (header.info.width + d - 1) div d
      let h = (header.info.height + d - 1) div d
      doAssert scaled.res.written == w * h * header.info.components,
        "fixture byte count"
      if name in ["grey_1x1_q75", "grey_7x5_q75", "grey_17x33_q75"]:
        # On the right and bottom edges the transform also averages padded samples.
        checkAverages(full, scaled, d, 4)

func spec420(w, h: int, script = skSequential, restart = 0): JpegSpec =
  JpegSpec(
    width: w,
    height: h,
    comps: 3,
    h: [2, 1, 1],
    v: [2, 1, 1],
    script: script,
    restart: restart,
    quality: 90,
  )

proc check420(w, h: int, script: ScriptKind) =
  let flat = encodeJpeg(spec420(w, h, script), newSeqWith(w * h * 3, 144'u8))
  for (scale, d) in Scales:
    let info = peekJpeg(flat).info
    doAssert outputWidth(info, scale) == (w + d - 1) div d, "rounded width"
    doAssert outputHeight(info, scale) == (h + d - 1) div d, "rounded height"
    for kind in JpegOutput:
      var opts = JpegOptions(scale: scale, output: kind)
      for fancy in [true, false]:
        opts.fancy = fancy
        let size = outputSize(info, opts)
        var dec: JpegDecoder
        var buf = guarded(size)
        let r = dec.decodeJpeg(flat, buf, opts)
        if kind == joCmyk:
          doAssert r.status == jsBadColour and r.written == 0 and
            r.mcusTotal == peekJpeg(flat).mcusTotal, "CMYK requires four components"
          doAssert peekJpeg(flat, opts).status == jsBadColour,
            "peek incompatible CMYK output"
        else:
          doAssert r.ok and r.written == size, "flat 4:2:0 decode"
          let side = 8 div d
          doAssert dec.comps[0].side == side, "luma block side"
          doAssert dec.comps[1].side == min(8, 2 * side) and
            dec.comps[2].side == min(8, 2 * side), "promoted chroma side"
          let ch = outputChannels(info, kind)
          for i in 0 ..< size:
            let expected =
              if kind in {joRgba, joBgra} and i mod ch == 3:
                255
              elif kind == joStored and i mod ch != 0:
                128
              else:
                144
            doAssert buf[i] == byte(expected), "DC-only samples"
        checkGuard(buf, size)

func fnv1a(data: openArray[byte]): uint64 =
  result = 0xCBF29CE484222325'u64
  for b in data:
    result = (result xor uint64(b)) * 0x100000001B3'u64

block libjpegReference:
  # Lines of `scaled.txt`: name, divisor, width, height, digest of libjpeg's samples.
  let lines = readFile(Fixtures / "scaled.txt").splitLines.filterIt(it.len > 0)
  doAssert lines.len >= 271, "reference lines missing: " & $lines.len
  var differing: seq[string]
  for line in lines:
    let fields = line.split(' ')
    doAssert fields.len == 5, line
    let name = fields[0]
    let scale =
      case fields[1]
      of "2":
        jscHalf
      of "4":
        jscQuarter
      of "8":
        jscEighth
      else:
        raiseAssert "unknown divisor: " & line
    let data = fixture(name)
    let info = peekJpeg(data).info
    var opts = JpegOptions(output: joStored, scale: scale)
    if info.components == 4:
      opts.output = joCmyk
    if name in ["enc_prog_many_scans_8x8", "enc_prog_deep_scans_8x8"]:
      opts.maxScans = 900
    let got = decode(data, info, opts)
    if not got.res.ok or $outputWidth(info, scale) != fields[2] or
        $outputHeight(info, scale) != fields[3] or
        fnv1a(got.pixels).toHex.toLowerAscii != fields[4]:
      differing.add name & "/" & fields[1]
  doAssert differing.len == 0, "differs from libjpeg: " & differing.join(" ")

block sizesAndOutputs:
  for (w, h) in [(1, 1), (7, 5), (17, 33), (35, 19)]:
    for script in [skSequential, skProgressive]:
      check420(w, h, script)
  let detailed = fixture("enc_420_inter_35x19")
  let detailInfo = peekJpeg(detailed).info
  for (scale, _) in Scales[1 .. ^1]:
    doAssert decode(
      detailed, detailInfo, JpegOptions(output: joStored, scale: scale, fancy: true)
    ) ==
      decode(
        detailed, detailInfo, JpegOptions(output: joStored, scale: scale, fancy: false)
      ), "promoted chroma copies directly"
  let data = fixture("cmyk_32x24_q90")
  let info = peekJpeg(data).info
  for (scale, _) in Scales:
    for fancy in [true, false]:
      let cmyk =
        decode(data, info, JpegOptions(scale: scale, output: joCmyk, fancy: fancy))
      doAssert cmyk.res.ok and
        cmyk.pixels ==
        decode(data, info, JpegOptions(output: joStored, scale: scale, fancy: fancy)).pixels,
        "scaled stored CMYK"

block sizeArithmetic:
  let info = JpegInfo(width: high(int), height: 3, components: 4)
  doAssert outputSize(info, JpegOptions(output: joRgba)) == 0,
    "unrepresentable full output"
  doAssert outputSize(info, JpegOptions(output: joStored, scale: jscHalf)) == 0,
    "unrepresentable scaled output"
  doAssert outputSize(info, JpegOptions(scale: jscEighth, output: joGrey)) ==
    high(int) div 8 + 1, "largest scaled axis"
  for (w, h) in [(0, 7), (7, 0), (-1, 7), (7, -1)]:
    let invalid = JpegInfo(width: w, height: h)
    doAssert outputSize(invalid, JpegOptions(output: joGrey)) == 0,
      "invalid source axis"
    doAssert outputSize(invalid, JpegOptions(scale: jscHalf, output: joGrey)) == 0,
      "invalid scaled source axis"
  doAssert outputSize(
    JpegInfo(width: 1, height: 1, components: -1), JpegOptions(output: joStored)
  ) == 0, "invalid channel count"

func marker(data: openArray[byte], code: byte): int =
  result = -1
  for i in 0 ..< data.len - 1:
    if data[i] == 0xFF and data[i + 1] == code:
      return i

func segmentEnd(data: openArray[byte], pos: int): int =
  pos + 2 + (int(data[pos + 2]) shl 8) + int(data[pos + 3])

proc splitTables(data: openArray[byte]): tuple[tables: JpegTables, image: seq[byte]] =
  var tables = @[0xFF'u8, 0xD8]
  result.image = tables
  var p = 2
  while p < data.len:
    let code = data[p + 1]
    if code == 0xDA:
      result.image.add data.toOpenArray(p, data.high)
      break
    let stop = segmentEnd(data, p)
    if code in [0xC4'u8, 0xDB]:
      tables.add data.toOpenArray(p, stop - 1)
    else:
      result.image.add data.toOpenArray(p, stop - 1)
    p = stop
  tables.add [0xFF'u8, 0xD9]
  doAssert readJpegTables(tables, result.tables) == jsOk

block overloadsAndReuse:
  let sequential = fixture("enc_420_nonint_35x19")
  let progressive = fixture("enc_prog_default_420_35x19")
  let sequential422 = fixture("ycc422_64x48_q75")
  let progressive422 = fixture("enc_prog_dcfirst_422_33x20")
  var dec: JpegDecoder
  for scale in [jscFull, jscEighth, jscHalf, jscQuarter, jscFull, jscHalf]:
    for data in [sequential, progressive, sequential422, progressive422]:
      let opts = JpegOptions(scale: scale, output: joRgba)
      let size = outputSize(peekJpeg(data, opts).info, opts)
      var buf = guarded(size)
      let expected = decode(data, peekJpeg(data).info, opts)
      if scale == jscEighth:
        var plain = opts
        plain.fancy = false
        doAssert expected == decode(data, peekJpeg(data).info, plain),
          "chroma filtered at 1/8"
      let reused = dec.decodeJpeg(data, buf, opts)
      doAssert reused == expected.res and buf[0 ..< size] == expected.pixels,
        "reused decoder differs"
      checkGuard(buf, size)
      let abbr = splitTables(data)
      doAssert peekJpeg(abbr.image, opts) == peekJpeg(data, opts),
        "peek abbreviated stream"
      buf = guarded(size)
      doAssert decodeJpeg(abbr.image, abbr.tables, buf, opts) == expected.res and
        buf[0 ..< size] == expected.pixels, "fresh abbreviated decoder differs"
      checkGuard(buf, size)
      buf = guarded(size)
      doAssert dec.decodeJpeg(abbr.image, abbr.tables, buf, opts) == expected.res and
        buf[0 ..< size] == expected.pixels, "reused abbreviated decoder differs"
      checkGuard(buf, size)

proc claimSize(data: seq[byte], w, h: int): seq[byte] =
  result = data
  let sof = max(marker(data, 0xC0), marker(data, 0xC2))
  doAssert sof >= 0
  result[sof + 5] = byte(h shr 8)
  result[sof + 6] = byte(h and 255)
  result[sof + 7] = byte(w shr 8)
  result[sof + 8] = byte(w and 255)

proc checkRefusal(
    data: openArray[byte], opts: JpegOptions, status: JpegStatus, message: string
) =
  let header = peekJpeg(data, opts)
  doAssert header.status == status, message & " (peek)"
  if opts.scale != jscFull and status == jsTooLarge:
    doAssert header.mcusTotal == 0, message & " (before accepting the frame)"
  var buf = guarded(1)
  let r = decodeJpeg(data, buf, opts)
  doAssert r.status == status and r.written == 0 and buf == guarded(1),
    message & " (decode)"

block limits:
  let source = fixture("enc_420_inter_35x19")
  let big = claimSize(source, 12000, 8000)
  var opts = JpegOptions(output: joStored, maxSamples: 1 shl 24)
  checkRefusal(big, opts, jsTooLarge, "full sample cap")
  opts.scale = jscEighth
  let header = peekJpeg(big, opts)
  doAssert header.ok and (header.info.width, header.info.height) == (12000, 8000),
    "large thumbnail peek"
  doAssert outputSize(header.info, opts) == 4_500_000, "large thumbnail size"
  var short = guarded(4_499_999)
  let tooShort = decodeJpeg(big, short.toOpenArray(0, 4_499_998), opts)
  doAssert tooShort.status == jsBufferSize and tooShort.written == 0 and
    short.allIt(it == Sentinel), "one byte short writes nothing"

  opts.maxSourceBlocks = 2_250_000
  doAssert peekJpeg(big, opts).ok, "exact block cap"
  dec opts.maxSourceBlocks
  checkRefusal(big, opts, jsTooLarge, "reduced source block cap")
  opts.maxSourceBlocks = 1 shl 22
  opts.maxWidth = 11999
  checkRefusal(big, opts, jsTooLarge, "source width cap")
  opts.maxWidth = 12000
  opts.maxHeight = 7999
  checkRefusal(big, opts, jsTooLarge, "source height cap")
  opts.maxHeight = 8000

  opts.output = joGrey
  opts.maxSamples = 44
  checkRefusal(source, opts, jsTooLarge, "scaled area times source components")
  opts.output = joRgba
  opts.maxSamples = 59
  checkRefusal(source, opts, jsTooLarge, "scaled area times output channels")
  opts.maxSamples = 60
  opts.maxSourceBlocks = 36
  doAssert decode(source, peekJpeg(source).info, opts).res.ok,
    "exact scaled sample and block caps"

  let prog = claimSize(fixture("enc_prog_default_420_35x19"), 12000, 8000)
  opts = JpegOptions(output: joStored, scale: jscEighth, maxSamples: 1 shl 24)
  checkRefusal(prog, opts, jsTooLarge, "dense progressive store cap")
  opts.maxSamples = (288_000_000 - (8 shl 20)) div 4
  doAssert peekJpeg(prog, opts).ok, "exact progressive store cap"
  dec opts.maxSamples
  checkRefusal(prog, opts, jsTooLarge, "one sample below the dense store cap")

proc checkSizes(
    data: seq[byte], sizes: openArray[(int, int, bool)], opts: JpegOptions, name: string
) =
  ## Peeks at frames that claim a size. The decode of an accepted one stops at a
  ## buffer that is too short, so none is decoded.
  for (w, h, fits) in sizes:
    let
      claim = claimSize(data, w, h)
      message = [name, $w, $h, $opts.scale, $opts.output].join(" ")
    if fits:
      doAssert peekJpeg(claim, opts).ok, message & " (peek)"
      var buf = guarded(1)
      doAssert decodeJpeg(claim, buf, opts).status == jsBufferSize, message
    else:
      checkRefusal(claim, opts, jsTooLarge, message)

block defaultLimits:
  const
    Colour = ["enc_420_inter_35x19", "enc_prog_default_420_35x19"]
    # 3 * 8192 * 10922 is just under 2^28 samples. At a reduced scale 1024 by 682
    # MCUs of six blocks are just under 2^22.
    FullSizes = [(8064, 6048, true), (8192, 10922, true), (8192, 10923, false)]
    ReducedSizes = [(8064, 6048, true), (16384, 10912, true), (16384, 10913, false)]
  for name in Colour:
    for (scale, _) in Scales:
      let sizes = if scale == jscFull: FullSizes else: ReducedSizes
      for output in [joStored, joRgb]:
        checkSizes(
          fixture(name), sizes, JpegOptions(scale: scale, output: output), name
        )
      checkSizes(
        fixture(name),
        [(8064, 6048, true)],
        JpegOptions(scale: scale, output: joRgba),
        name,
      )
  # Exactly 2^28 samples, and one row more.
  for name in ["cmyk_32x24_q90", "ycck_32x24_q90", "progressive_cmyk_32x24"]:
    let sizes = [(8192, 8192, true), (8192, 8193, false)]
    checkSizes(fixture(name), sizes, JpegOptions(output: joCmyk), name)
  for name in ["grey_7x5_q75", "progressive_grey_17x33"]:
    let sizes = [(16384, 16384, true), (16384, 16385, false)]
    checkSizes(fixture(name), sizes, JpegOptions(output: joGrey), name)

block uploads:
  # `uploadLimits`, and a copy of it with another scale, as docs/limits.md shows.
  doAssert uploadLimits.maxSamples == 80_000_000 and
    uploadLimits.maxSourceBlocks == 1_300_000 and uploadLimits.maxScans == 50
  var rest = uploadLimits
  rest.maxSamples = JpegOptions().maxSamples
  rest.maxSourceBlocks = JpegOptions().maxSourceBlocks
  rest.maxScans = JpegOptions().maxScans
  doAssert rest == JpegOptions(), "the other fields are the defaults"
  proc scaled(scale: JpegScale): JpegOptions =
    result = uploadLimits
    result.scale = scale

  for name in ["enc_420_inter_35x19", "ycc444_7x5_q75", "enc_prog_default_420_35x19"]:
    for (scale, _) in Scales:
      checkSizes(fixture(name), [(6400, 4166, true)], scaled(scale), name)
    checkSizes(fixture(name), [(6400, 4167, false)], uploadLimits, name)
  for scale in [jscHalf, jscQuarter, jscEighth]:
    checkSizes(
      fixture("ycc444_7x5_q75"), [(6400, 4400, false)], scaled(scale), "blocks"
    )
  let deep = fixture("enc_prog_deep_scans_8x8")
  var
    dec: JpegDecoder
    buf = guarded(8 * 8 * 3)
  doAssert dec.decodeJpeg(deep, buf, uploadLimits).status == jsBadScan and
    dec.scans == 50, "scan limit for uploads"

block fullPlaneCap:
  var bad = claimSize(fixture("enc_four_comp_24x16"), 65535, 1)
  let sof = marker(bad, 0xC0)
  for ci in 0 ..< 4:
    bad[sof + 11 + 3 * ci] = 0x44
  let opts = JpegOptions(output: joStored, maxSamples: 262140)
  let header = peekJpeg(bad, opts)
  doAssert header.status == jsTooLarge and header.mcusTotal == 2048,
    "peek applies the full-size plane cap"
  var buf = guarded(outputSize(header.info, opts))
  let r = decodeJpeg(bad, buf, opts)
  doAssert r.status == jsTooLarge and r.written == 0 and buf.allIt(it == Sentinel),
    "full-size plane cap"

block scanWork:
  let many = fixture("enc_prog_many_scans_8x8")
  let large = claimSize(many, 65535, 65535)
  var opts = JpegOptions(output: joStored, scale: jscEighth, maxSamples: high(int))
  checkRefusal(large, opts, jsTooLarge, "many-scans stream exceeds padded block cap")
  opts.maxScans = 4
  var dec: JpegDecoder
  var buf = guarded(1)
  let r = dec.decodeJpeg(many, buf, opts)
  doAssert r.status == jsBadScan and dec.scans == 4, "progressive scan cap"

  let spec = JpegSpec(
    width: 512,
    height: 384,
    comps: 1,
    h: [1, 0, 0],
    v: [1, 0, 0],
    script: skProgressive,
    quality: 75,
  )
  let smallStream = encodeJpeg(spec, newSeqWith(spec.width * spec.height, 144'u8))
  doAssert smallStream.len < 2048, "small stream with thousands of source blocks"
  opts.maxSourceBlocks = 3072
  opts.maxScans = 3
  let header = peekJpeg(smallStream, opts)
  doAssert header.ok and header.mcusTotal == opts.maxSourceBlocks
  buf = guarded(outputSize(header.info, opts))
  let limited = dec.decodeJpeg(smallStream, buf, opts)
  doAssert limited.status == jsBadScan and dec.scans == 3 and limited.mcus == 3072,
    "scan cap counts passes over source blocks"
  checkGuard(buf, limited.written)

func intactNeighbours(whole: JpegDecoder, x, y: int): bool =
  ## Whether the MCUs around that of pixel `x`, `y` are good, so that the chroma filter
  ## reads what it reads in the intact picture. `whole` holds the states of all rows.
  let mx = x div whole.mcuW
  let my = y div whole.mcuH
  let left = max(0, (x - 1) div whole.mcuW)
  let right = min(whole.mcusX - 1, (x + 1) div whole.mcuW)
  let top = max(0, (y - 1) div whole.mcuH)
  let bottom = min(whole.mcusY - 1, (y + 1) div whole.mcuH)
  result = true
  for ny in top .. bottom:
    for nx in left .. right:
      if (nx != mx or ny != my) and whole.mcuStates[ny * whole.mcusX + nx] != good:
        return false

proc checkPartial(
    data: openArray[byte],
    dec: var JpegDecoder,
    opts: JpegOptions,
    intact: Picture,
    dcOnly = false,
): JpegStatus =
  let info = intact.res.info
  let full = decode(data, info, JpegOptions(output: joStored))
  let w = outputWidth(info, opts.scale)
  let h = outputHeight(info, opts.scale)
  let size = w * h * 4
  var buf = guarded(size)
  let r = dec.decodeJpeg(data, buf, opts)
  doAssert r.outcome == full.res.outcome, "partial decode outcome"
  let fresh = decode(data, info, opts)
  doAssert r == fresh.res and buf[0 ..< size] == fresh.pixels,
    "partial picture depended on previous decoder contents"
  checkGuard(buf, size)
  # `dec` may hold only the last rows. The states of all are those of a whole store.
  var whole: JpegDecoder
  var kept = newSeq[byte](size)
  let reference = decodeImpl(whole, data, JpegTables(), kept, opts, wholeStore = true)
  doAssert reference == r and kept == fresh.pixels, "a whole store reads otherwise"
  if opts.scale == jscEighth:
    var plain = opts
    plain.fancy = false
    doAssert buf[0 ..< size] == decode(data, info, plain).pixels,
      "damaged chroma filtered at 1/8"
  if r.written == 0:
    doAssert buf == guarded(size), "write before scan"
  else:
    doAssert r.written == size, "partial scaled byte count"
    for y in 0 ..< h:
      let my = y div whole.mcuH
      for x in 0 ..< w:
        let mx = x div whole.mcuW
        let i = (y * w + x) * 4
        let state = whole.mcuStates[my * whole.mcusX + mx]
        if state == missing:
          doAssert buf[i .. i + 3] == @[opts.fill, opts.fill, opts.fill, opts.fillAlpha],
            "missing MCU fill rectangle"
        else:
          doAssert buf[i + 3] == 255, "alpha of a good or guessed MCU"
          # A truncated progressive scan may leave valid blocks at lower precision.
          if dcOnly or (
            state == good and not info.progressive and
            (not opts.fancy or intactNeighbours(whole, x, y))
          ):
            doAssert buf[i .. i + 3] == intact.pixels[i .. i + 3], "good MCU changed"
  result = r.status

block damage:
  for name in [
    "ycc420_64x48_rst2", "ycc422_64x48_q75", "enc_prog_rst_420_48x24",
    "enc_prog_dcfirst_422_33x20",
  ]:
    let data = fixture(name)
    let info = peekJpeg(data).info
    let other = fixture("progressive_64x48")
    let firstScan = segmentEnd(data, marker(data, 0xDA))
    for (scale, _) in Scales:
      for fancy in [true, false]:
        let opts = JpegOptions(
          scale: scale, output: joRgba, fancy: fancy, fill: 29, fillAlpha: 71
        )
        let intact = decode(data, info, opts)
        var dec: JpegDecoder
        var seeded = guarded(outputSize(peekJpeg(other).info, opts))
        var cut = firstScan
        while cut < data.len:
          doAssert dec.decodeJpeg(other, seeded, opts).ok
          discard checkPartial(data.toOpenArray(0, cut - 1), dec, opts, intact)
          cut += max(1, (data.len - firstScan) div 32)
        let restart = marker(data, 0xD0)
        if restart >= 0:
          var broken = data
          broken[restart + 1] = 0xD7
          doAssert checkPartial(broken, dec, opts, intact) == jsDamaged,
            "damaged restart"

block partialDc:
  let spec = spec420(48, 24, skProgressivePlain, restart = 2)
  let data = encodeJpeg(spec, newSeqWith(spec.width * spec.height * 3, 144'u8))
  let stop = marker(data, 0xD0)
  doAssert stop > segmentEnd(data, marker(data, 0xDA)), "first DC restart marker"
  for (scale, _) in Scales:
    let opts = JpegOptions(scale: scale, output: joRgba, fill: 29, fillAlpha: 71)
    let info = peekJpeg(data).info
    let intact = decode(data, info, opts)
    var dec: JpegDecoder
    doAssert checkPartial(
      data.toOpenArray(0, stop - 1), dec, opts, intact, dcOnly = true
    ) == jsTruncated, "partial progressive DC scan"
    doAssert dec.mcuStates.count(good) == 2,
      "DC restart interval contributes two frame MCUs"
