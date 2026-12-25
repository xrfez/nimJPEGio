## Checks metadata before the first scan, including damaged TIFF directories.
## Checked with the EXIF header, directory, entry, rational and orientation
## validation disabled individually, with metadata collected after SOS, and
## with JFIF length and density selection checks removed. Suppressing the
## fixture orientations or ICC extraction also failed, as did disagreeing
## with the probe and skipping the rational offset check on generated blocks.

import std/[assertions, math, os, random]
import nimJPEGio
import ./utils/jpegprobe

const
  Soi = @[0xFF'u8, 0xD8]
  Eoi = @[0xFF'u8, 0xD9]
  Frame = @[0xFF'u8, 0xC2, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0]
  DcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 0, 0, 0x7F]
  AcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 1, 63, 0, 0x7F]
  Orientation = 0x0112
  XResolution = 0x011A
  YResolution = 0x011B
  ResolutionUnit = 0x0128
  Short = 3
  Long = 4
  Rational = 5
  Stored = JpegOptions(output: joStored)

func bytes(s: string): seq[byte] =
  for c in s:
    result.add byte(c)

func word(value: uint32, size: int, little: bool): seq[byte] =
  result = newSeq[byte](size)
  for i in 0 ..< size:
    let shift =
      if little:
        i
      else:
        size - i - 1
    result[i] = byte((value shr (8 * shift)) and 0xFF)

func segment(marker: byte, payload: openArray[byte]): seq[byte] =
  result = @[0xFF'u8, marker] & word(uint32(payload.len + 2), 2, false) & @payload

func jfif(unit: byte, x, y: int): seq[byte] =
  segment(
    0xE0,
    bytes("JFIF\0") & @[1'u8, 1, unit] & word(uint32(x), 2, false) &
      word(uint32(y), 2, false) & @[0'u8, 0],
  )

func tiffHeader(little: bool, offset = 8'u32): seq[byte] =
  let order = if little: "II" else: "MM"
  bytes(order) & word(42, 2, little) & word(offset, 4, little)

func entry(tag, kind: int, value: uint32, little: bool, count = 1'u32): seq[byte] =
  result =
    word(uint32(tag), 2, little) & word(uint32(kind), 2, little) & word(
      count, 4, little
    )
  if kind == Short:
    result.add word(value, 2, little)
    result.add [0'u8, 0]
  else:
    result.add word(value, 4, little)

func tiff(
    little: bool, entries: openArray[seq[byte]], tail: seq[byte] = @[], next = 0'u32
): seq[byte] =
  result = tiffHeader(little) & word(uint32(entries.len), 2, little)
  for e in entries:
    result.add e
  result.add word(next, 4, little)
  result.add tail

func exif(tiff: openArray[byte]): seq[byte] =
  segment(0xE1, bytes("Exif\0\0") & @tiff)

func image(before: seq[byte] = @[], between: seq[byte] = @[]): seq[byte] =
  result = Soi & @[0xFF'u8, 0xDB, 0, 67, 0]
  for i in 0 ..< 64:
    result.add 1
  for selector in [0'u8, 0x10]:
    result.add @[0xFF'u8, 0xC4, 0, 20, selector, 1]
    for i in 0 ..< 16:
      result.add 0
  result.add Frame & before & DcScan & between & AcScan & Eoi

func density(x, y: float64, unit: JpegDensityUnit): JpegDensity =
  JpegDensity(x: x, y: y, unit: unit)

proc expectFacts(info, expected: JpegInfo, label: string) =
  doAssert info.jfif == expected.jfif, label & ": JFIF"
  doAssert info.density == expected.density, label & ": JFIF density"
  doAssert info.exif == expected.exif, label & ": EXIF state " & $info.exif
  doAssert info.exifDensity == expected.exifDensity, label & ": EXIF density"
  doAssert info.orientation == expected.orientation, label & ": orientation"
  doAssert info.icc == expected.icc and info.xmp == expected.xmp, label & ": ICC/XMP"

proc checkImage(
    data: openArray[byte], expected: JpegInfo, label: string, width = 1, height = 1
): seq[byte] =
  let header = peekJpeg(data)
  doAssert header.ok, label & ": peek " & $header.status
  doAssert (header.info.width, header.info.height) == (width, height), label & ": size"
  expectFacts(header.info, expected, label)
  let size = outputSize(header.info, Stored)
  var
    dec: JpegDecoder
    tables: JpegTables
    dst = newSeq[byte](size)
  result = newSeq[byte](size)
  let decoded = decodeJpeg(dec, data, tables, result, Stored)
  doAssert decoded.ok and decoded.info == header.info, label & ": decode info"
  template checkDecode(call: JpegResult) =
    doAssert call == decoded and dst == result, label & ": overloads"

  checkDecode(decodeJpeg(dec, data, dst, Stored))
  checkDecode(decodeJpeg(data, tables, dst, Stored))
  checkDecode(decodeJpeg(data, dst, Stored))

proc check(
    before: seq[byte], expected: JpegInfo, label: string, between: seq[byte] = @[]
) =
  doAssert checkImage(image(before, between), expected, label) == @[128'u8],
    label & ": pixels"

let
  inch = density(300, 240, juInch)
  defaultInch = density(0, 0, juInch)
  orient = entry(Orientation, Short, 6, true)
  upright = entry(Orientation, Long, 1, true)
  exifSix = exif(tiff(true, [orient]))
  icc = segment(0xE2, bytes("ICC_PROFILE\0"))
  xmp = segment(0xE1, bytes("http://ns.adobe.com/xap/1.0/\0"))

block noExif:
  check(@[], JpegInfo(), "no metadata")
  check(
    segment(0xE1, bytes("Exif\0")) & segment(0xE2, bytes("ICC_PROFILE")) &
      segment(0xE0, bytes("JFIF!") & newSeq[byte](9)),
    JpegInfo(),
    "different identifiers",
  )
  check(
    segment(0xE0, bytes("JFIF\0") & @[1'u8, 1, 1, 0, 1, 0, 1, 0]),
    JpegInfo(),
    "short JFIF",
  )
  check(icc & xmp, JpegInfo(icc: true, xmp: true), "identified, empty ICC and XMP")
  let extended = segment(0xE1, bytes("http://ns.adobe.com/xmp/extension/\0"))
  check(extended, JpegInfo(xmp: true), "extended XMP presence")

block validExif:
  for little in [false, true]:
    let shortOrientation = entry(Orientation, Short, 8, little)
    let longOrientation = entry(Orientation, Long, 1, little)
    let unit = entry(ResolutionUnit, Short, 3, little)
    check(
      exif(tiff(little, [shortOrientation, unit])),
      JpegInfo(exif: jeRead, orientation: 8, exifDensity: density(0, 0, juCm)),
      "SHORT orientation and cm",
    )
    check(
      exif(tiff(little, [longOrientation])),
      JpegInfo(exif: jeRead, orientation: 1, exifDensity: defaultInch),
      "LONG orientation and default unit",
    )
  for (value, unit) in [(1'u32, juNone), (2'u32, juInch), (4'u32, juUnknown)]:
    check(
      exif(tiff(true, [entry(ResolutionUnit, Short, value, true)])),
      JpegInfo(exif: jeRead, exifDensity: density(0, 0, unit)),
      "EXIF unit " & $value,
    )
  let nested = word(1, 2, true) & orient & word(0, 4, true)
  check(
    exif(tiff(true, [entry(0x8769, Long, 26, true)], nested, next = 26)),
    JpegInfo(exif: jeRead, exifDensity: defaultInch),
    "only IFD0",
  )

block damagedHeader:
  let valid = tiff(true, [orient])
  let damaged = JpegInfo(exif: jeDamaged)
  check(exif(@[]), damaged, "short TIFF header")
  let validBig = tiff(false, [entry(Orientation, Short, 6, false)])
  check(exif(word(0, 2, false) & validBig[2 .. ^1]), damaged, "bad byte order")
  check(
    exif(valid[0 .. 1] & word(43, 2, true) & valid[4 .. ^1]), damaged, "bad TIFF magic"
  )
  for offset in [0'u32, 7, 8, 9, high(uint32)]:
    check(exif(tiffHeader(true, offset)), damaged, "directory offset " & $offset)
  check(
    exif(tiffHeader(true, 0) & word(0, 2, true)), damaged, "directory in TIFF header"
  )
  check(exif(tiffHeader(true) & @[0'u8]), damaged, "cut directory count")
  check(
    exif(tiffHeader(true) & word(2, 2, true) & orient & @[0'u8]),
    JpegInfo(exif: jeDamaged, orientation: 6, exifDensity: defaultInch),
    "cut directory",
  )

block damagedEntries:
  let damaged = JpegInfo(exif: jeDamaged, exifDensity: defaultInch)
  check(
    exif(tiff(true, [orient, upright])),
    JpegInfo(exif: jeDamaged, orientation: 6, exifDensity: defaultInch),
    "duplicate tag",
  )
  let wrongOrientation = entry(Orientation, Rational, 1, true)
  check(exif(tiff(true, [wrongOrientation, orient])), damaged, "invalid first tag")
  check(exif(tiff(true, [wrongOrientation])), damaged, "wrong orientation type")
  check(
    exif(tiff(true, [entry(Orientation, Short, 6, true, count = 2)])),
    damaged,
    "wrong orientation count",
  )
  check(
    exif(tiff(true, [entry(ResolutionUnit, Long, 2, true)])),
    JpegInfo(exif: jeDamaged),
    "wrong unit type",
  )
  check(
    exif(tiff(true, [entry(ResolutionUnit, Short, 2, true, count = 0)])),
    JpegInfo(exif: jeDamaged),
    "wrong unit count",
  )
  check(
    exif(tiff(true, [entry(XResolution, Long, 1, true)])),
    damaged,
    "wrong resolution type",
  )
  for value in [0'u32, 9, high(uint32)]:
    check(
      exif(tiff(true, [entry(Orientation, Long, value, true)])),
      damaged,
      "invalid orientation " & $value,
    )

block rationals:
  let
    x = entry(XResolution, Rational, 38, true)
    y = entry(YResolution, Rational, 46, true)
    fraction = word(11811, 4, true) & word(100, 4, true)
  check(
    exif(tiff(true, [x, y], fraction & fraction)),
    JpegInfo(exif: jeRead, exifDensity: density(118.11, 118.11, juInch)),
    "last rational fits",
  )
  check(
    exif(tiff(true, [x, y], word(1, 4, true) & word(0, 4, true) & fraction)),
    JpegInfo(exif: jeDamaged, exifDensity: density(0, 118.11, juInch)),
    "zero denominator",
  )
  for offset in [26'u32, 27, 32, 33, 34, high(uint32)]:
    let res = entry(XResolution, Rational, offset, true)
    check(
      exif(tiff(true, [res], fraction[0 ..< 7])),
      JpegInfo(exif: jeDamaged, exifDensity: defaultInch),
      "rational offset " & $offset,
    )

block winners:
  check(
    exifSix & exif(tiff(true, [upright])),
    JpegInfo(exif: jeRead, exifDensity: defaultInch, orientation: 6),
    "first EXIF",
  )
  check(exif(@[]) & exifSix, JpegInfo(exif: jeDamaged), "damaged first EXIF")
  check(
    jfif(0, 1, 1) & jfif(1, 300, 240), JpegInfo(jfif: true, density: inch), "last JFIF"
  )
  check(
    jfif(1, 300, 240) & jfif(255, 0, 7),
    JpegInfo(jfif: true, density: density(0, 7, juUnknown)),
    "unknown JFIF unit",
  )
  check(
    jfif(2, 118, 118), JpegInfo(jfif: true, density: density(118, 118, juCm)), "JFIF cm"
  )
  check(
    @[], JpegInfo(), "metadata between scans", exifSix & jfif(1, 300, 240) & icc & xmp
  )
  check(
    jfif(1, 300, 240) & exifSix,
    JpegInfo(
      jfif: true, density: inch, exif: jeRead, exifDensity: defaultInch, orientation: 6
    ),
    "first scan keeps its facts",
    exif(@[]) & jfif(0, 1, 1) & icc & xmp,
  )
  let cut = image(exifSix)
  let sos = cut.len - DcScan.len - AcScan.len - Eoi.len
  let header = peekJpeg(cut.toOpenArray(0, sos))
  doAssert header.ok and header.info.orientation == 6, "cut before a scan"

block dpi:
  let exifInch = density(200, 210, juInch)
  doAssert pixelsPerInch(JpegInfo(density: inch, exifDensity: exifInch)) == inch,
    "JFIF first"
  for jfif in [
    density(300, 240, juNone),
    density(300, 240, juUnknown),
    density(0, 240, juInch),
    density(300, 0, juInch),
  ]:
    doAssert pixelsPerInch(JpegInfo(density: jfif, exifDensity: exifInch)) == exifInch,
      "use EXIF for unusable JFIF"
  doAssert pixelsPerInch(JpegInfo(density: density(100, 200, juCm))) ==
    density(254, 508, juInch), "convert JFIF cm"
  doAssert pixelsPerInch(JpegInfo(exifDensity: density(0, 2, juInch))) == JpegDensity(),
    "no complete density"
  doAssert pixelsPerInch(JpegInfo()) == JpegDensity(), "no density"

proc withoutMetadata(data: seq[byte]): seq[byte] =
  var start = 0
  for s in jpegSegments(data):
    if s.kind in {jkExif, jkIcc, jkXmp}:
      result.add data.toOpenArray(start, s.whole.a - 1)
      start = s.whole.b + 1
  result.add data.toOpenArray(start, data.high)

block fixtures:
  let dir = currentSourcePath().parentDir / "data" / "meta"
  let camera = bytes(readFile(dir / "camera.jpg"))
  let cameraFacts = JpegInfo(
    jfif: true,
    density: inch,
    exif: jeRead,
    exifDensity: inch,
    orientation: 6,
    icc: true,
    xmp: true,
  )
  let cameraPixels = checkImage(camera, cameraFacts, "camera", 24, 16)
  let strippedCamera = JpegInfo(jfif: true, density: inch)
  doAssert cameraPixels ==
    checkImage(withoutMetadata(camera), strippedCamera, "camera without EXIF", 24, 16),
    "orientation 6 preserves pixels"
  var profile: seq[byte]
  doAssert readIccProfile(camera, profile) == jsOk
  doAssert profile == bytes(readFile(dir / "camera.icc"))
  var comments = 0
  for s in jpegSegments(camera):
    if s.kind == jkComment:
      inc comments
      doAssert camera[s.body] == bytes("made from formulas")
  doAssert comments == 1

  let motorola = bytes(readFile(dir / "motorola.jpg"))
  let ratio = density(1, 1, juNone)
  let motorolaFacts = JpegInfo(
    jfif: true,
    density: ratio,
    exif: jeRead,
    exifDensity: density(118.11, 118.11, juCm),
    orientation: 3,
  )
  let motorolaPixels = checkImage(motorola, motorolaFacts, "motorola", 16, 24)
  doAssert motorolaPixels ==
    checkImage(
      withoutMetadata(motorola),
      JpegInfo(jfif: true, density: ratio),
      "motorola without EXIF",
      16,
      24,
    ), "orientation 3 preserves pixels"
  var dec: JpegDecoder
  doAssert probe(dec, camera, Stored).status == jsOk
  doAssert probe(dec, motorola, Stored).status == jsOk
  let dpi = pixelsPerInch(peekJpeg(motorola).info)
  doAssert dpi.unit == juInch and abs(dpi.x - 299.9994) < 1e-9 and dpi.y == dpi.x

block randomExif:
  var rng = initRand(20261224)
  for i in 0 ..< 4096:
    let little = (i and 1) == 0
    var blockBytes = newSeq[byte](rng.rand(100))
    for b in blockBytes.mitems:
      b = byte(rng.rand(255))
    if i mod 4 >= 1:
      blockBytes = tiffHeader(little) & blockBytes
    if i mod 4 >= 2:
      let e = entry(XResolution, Rational, uint32(rng.rand(140)), little)
      let o = entry(Orientation, Long, uint32(rng.rand(16)), little)
      blockBytes = tiff(little, [e, o], blockBytes)
    let stream = image(exif(blockBytes))
    let header = peekJpeg(stream)
    var dst: array[1, byte]
    let decoded = decodeJpeg(stream, dst, Stored)
    doAssert header.ok and decoded.ok and header.info == decoded.info and dst == [
      128'u8
    ]
    doAssert header.info.orientation in 0 .. 8
    for value in [header.info.exifDensity.x, header.info.exifDensity.y]:
      doAssert classify(value) notin {fcNan, fcInf, fcNegInf}
