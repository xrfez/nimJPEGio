## Metadata round trips and refusals through both encoders and both tables writers.
## Seen to fail when metadata was ignored, when the marker order changed, and
## with each density, segment, shared-table and output-size check bypassed.
## Appending the grown destination as metadata corrupted the aliased output.
## The copy round trip was seen to fail with the two names unexported, with the
## orientation left unset on turned pixels and with copying XMP or ICC left out.
## Seen to fail when `readJpeg` dropped the stored copy's orientation or
## `upright` returned the unturned pixels.

import std/[assertions, importutils, math, os, tempfiles]
import nimJPEGio
import nimJPEGio/bitwriter
import nimJPEGio/encoder {.all.}
from nimJPEGio/segments import nil

const
  Models =
    [(jlGrey, jcGrey, 1), (jlRgb, jcYCbCr, 3), (jlRgb, jcRgb, 3), (jlCmyk, jcCmyk, 4)]
  Prefix = @[0x12'u8, 0x34, 0x56]
  Soi = @[0xFF'u8, 0xD8]
  Exif = [
    0x49'u8, 0x49, 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0,
    0, 0,
  ]
  Xmp = [byte('<'), byte('x'), byte('/'), byte('>')]
  Comment = [byte('h'), byte('i'), 0xFF]
  Extra = [1'u8, 0xFF, 0xDA]

proc samples(count: int): seq[byte] =
  result = newSeq[byte](count)
  for i in 0 ..< count:
    result[i] = byte(i mod 251)

proc encode(
    enc: var JpegEncoder,
    reuse: bool,
    pixels: openArray[byte],
    dst: var seq[byte],
    opts: JpegEncodeOptions,
): JpegStatus =
  if reuse:
    result = enc.encodeJpeg(pixels, 8, 8, dst, opts)
  else:
    result = encodeJpeg(pixels, 8, 8, dst, opts)

proc checkTables(opts: JpegEncodeOptions, wanted: JpegStatus, label: string) =
  for initial in [newSeq[byte](), Prefix]:
    var baseline = initial
    let plain = JpegEncodeOptions(layout: opts.layout, colour: opts.colour)
    doAssert writeJpegTables(plain, baseline) == jsOk, "reference tables"
    for internal in [false, true]:
      var dst = initial
      let status =
        if internal:
          segments.writeJpegTables(opts, dst)
        else:
          writeJpegTables(opts, dst)
      doAssert status == wanted, label & " tables status: " & $status
      let expected = if wanted == jsOk: baseline else: initial
      doAssert dst == expected, label & " tables bytes"

proc refused(opts: JpegEncodeOptions, channels: int, label: string) =
  privateAccess(JpegEncoder)
  var enc: JpegEncoder
  let pixels = samples(64 * channels)
  for reuse in [false, true]:
    for initial in [newSeq[byte](), Prefix]:
      var dst = initial
      let status = enc.encode(reuse, pixels, dst, opts)
      doAssert status == jsBadMetadata, label & " encoder status: " & $status
      doAssert dst == initial, label & " refused write changed dst"
  for row in enc.rows:
    doAssert row.len == 0, label & " refused write prepared pixel rows"
  checkTables(opts, jsBadMetadata, label)

block densities:
  for (layout, colour, channels) in Models[0 .. 1]:
    var enc: JpegEncoder
    let pixels = samples(64 * channels)
    let cases = [
      (JpegDensity(x: 1, y: 1), 1.0, 1.0),
      (JpegDensity(x: 72, y: 72, unit: juInch), 72.0, 72.0),
      (JpegDensity(x: 300, y: 300, unit: juInch), 300.0, 300.0),
      (JpegDensity(x: 118, y: 100, unit: juCm), 118.0, 100.0),
      (JpegDensity(x: 72.49, y: 72.5, unit: juInch), 72.0, 73.0),
      (JpegDensity(x: 0.5, y: 65_535.4), 1.0, 65_535.0),
    ]
    for (density, x, y) in cases:
      let opts = JpegEncodeOptions(layout: layout, colour: colour, density: density)
      let expected = JpegDensity(x: x, y: y, unit: density.unit)
      for reuse in [false, true]:
        var dst: seq[byte]
        let label = $density & " " & $colour
        doAssert enc.encode(reuse, pixels, dst, opts) == jsOk, label & " write"
        let header = peekJpeg(dst)
        doAssert header.status == jsOk and header.info.jfif, label & " JFIF"
        doAssert header.info.density == expected, label & " density readback"
      checkTables(opts, jsOk, $density)

  for value in [0.4, 0.0, -1.0, 65_535.5, 65_535.6, 65_536.0, Inf, NegInf, NaN]:
    for (axis, density) in [
      ("x", JpegDensity(x: value, y: 1)), ("y", JpegDensity(x: 1, y: value))
    ]:
      refused(JpegEncodeOptions(density: density), 3, "density " & axis & " " & $value)
  refused(
    JpegEncodeOptions(density: JpegDensity(x: 1, y: 1, unit: juUnknown)),
    3,
    "unknown density unit",
  )

block unsupportedDensity:
  for (layout, colour, channels) in Models:
    for shared in [false, true]:
      if shared or colour in {jcRgb, jcCmyk}:
        for density in [
          JpegDensity(x: 72, y: 72, unit: juInch),
          JpegDensity(x: 1, y: 1, unit: juCm),
          JpegDensity(x: 1.1, y: 1),
        ]:
          let opts = JpegEncodeOptions(
            layout: layout, colour: colour, sharedTables: shared, density: density
          )
          refused(
            opts, channels, "density unavailable for " & $colour & " shared=" & $shared
          )

proc decoded(data: seq[byte]): seq[byte] =
  let opts = JpegOptions(output: joStored)
  let header = peekJpeg(data, opts)
  doAssert header.status == jsOk, "peek for pixel comparison"
  result = newSeq[byte](outputSize(header.info, opts))
  let reply = decodeJpeg(data, result, opts)
  doAssert reply.status == jsOk and reply.written == result.len,
    "decode for pixel comparison"

proc checkHeaders(
    data, metadata, profile: seq[byte], colour: JpegColour, expected: JpegDensity
) =
  let
    header = peekJpeg(data)
    jfif = colour in {jcGrey, jcYCbCr}
    first = if jfif: jkJfif else: jkAdobe
  doAssert header.status == jsOk and header.info.colour == colour,
    "metadata header model"
  doAssert header.info.jfif == jfif and header.info.adobe == not jfif,
    "metadata model marker"
  doAssert header.info.density == expected, "metadata header density"
  doAssert header.info.exif == jeRead and header.info.orientation == 6 and
    header.info.icc and header.info.xmp, "metadata header facts"
  doAssert data[0 .. 1] == Soi, "SOI before metadata"
  var
    joined: seq[byte]
    kinds: seq[JpegSegmentKind]
    endOfModel = 0
    chunks = 0
  for s in jpegSegments(data):
    kinds.add s.kind
    case s.kind
    of jkJfif, jkAdobe:
      doAssert s.whole.a == Soi.len, "model marker immediately after SOI"
      endOfModel = s.whole.b + 1
    of jkExif:
      doAssert data[s.body] == @Exif, "Exif segment bytes"
    of jkXmp:
      doAssert data[s.body] == @Xmp, "XMP segment bytes"
    of jkComment:
      doAssert data[s.body] == @Comment, "comment segment bytes"
    of jkIcc:
      inc chunks
    of jkOther, jkXmpExtended:
      if s.marker == 0xEF:
        doAssert data[s.body] == @Extra, "custom APP segment bytes"
      elif s.marker == 0xDB:
        doAssert s.whole.a == endOfModel + metadata.len, "first DQT after all metadata"
        break
  var expectedKinds = @[first, jkExif, jkXmp, jkIcc]
  if profile.len == 65_520:
    expectedKinds.add jkIcc
  expectedKinds.add [jkComment, jkOther, jkOther]
  doAssert kinds == expectedKinds and chunks == (profile.len + 65_518) div 65_519,
    "metadata marker order and ICC chunk count"
  doAssert data[endOfModel ..< endOfModel + metadata.len] == metadata,
    "metadata wire bytes"
  doAssert readIccProfile(data, joined) == jsOk and joined == profile, "ICC readback"

block metadata:
  var enc: JpegEncoder
  for (layout, colour, channels) in Models:
    let
      pixels = samples(64 * channels)
      jfif = colour in {jcGrey, jcYCbCr}
      plain = JpegEncodeOptions(layout: layout, colour: colour)
    var bare: seq[byte]
    doAssert encodeJpeg(pixels, 8, 8, bare, plain) == jsOk, "unadorned JPEG"
    for size in [65_519, 65_520]:
      let profile = samples(size)
      var opts = plain
      if jfif:
        opts.density = JpegDensity(x: 300, y: 72, unit: juInch)
      doAssert addExif(opts.segments, Exif) == jsOk, "build Exif"
      doAssert addXmp(opts.segments, Xmp) == jsOk, "build XMP"
      doAssert addIccProfile(opts.segments, profile) == jsOk, "build ICC"
      doAssert addComment(opts.segments, Comment) == jsOk, "build COM"
      doAssert addSegment(opts.segments, 0xEF, Extra) == jsOk, "build APP15"
      let expected =
        if jfif:
          opts.density
        else:
          JpegDensity()
      for reuse in [false, true]:
        for initial in [newSeq[byte](), Prefix]:
          var dst = initial
          doAssert enc.encode(reuse, pixels, dst, opts) == jsOk, "metadata write"
          doAssert dst[0 ..< initial.len] == initial, "metadata append prefix"
          let image = dst[initial.len .. ^1]
          checkHeaders(image, opts.segments, profile, colour, expected)
          doAssert decoded(image) == decoded(bare), "metadata changed decoded pixels"
      checkTables(opts, jsOk, "complete-stream options")

block sharedTables:
  var enc: JpegEncoder
  for (layout, colour, channels) in Models:
    let pixels = samples(64 * channels)
    var opts = JpegEncodeOptions(layout: layout, colour: colour, sharedTables: true)
    for reuse in [false, true]:
      var dst = Prefix
      doAssert enc.encode(reuse, pixels, dst, opts) == jsOk,
        "empty abbreviated metadata"
      doAssert dst[0 ..< Prefix.len] == Prefix, "abbreviated append prefix"
      var count = 0
      for s in jpegSegments(dst.toOpenArray(Prefix.len, dst.high)):
        inc count
        doAssert s.marker notin 0xE0 .. 0xEF and s.marker notin [0xDB, 0xFE],
          "abbreviated image marker"
      doAssert count > 0, "abbreviated headers"
    checkTables(opts, jsOk, "abbreviated options")
    doAssert addComment(opts.segments, Comment) == jsOk, "build one comment"
    refused(opts, channels, "shared segments " & $colour)
    opts.sharedTables = false
    for reuse in [false, true]:
      var dst: seq[byte]
      doAssert enc.encode(reuse, pixels, dst, opts) == jsOk, "single segment write"
      var kinds: seq[JpegSegmentKind]
      for s in jpegSegments(dst):
        if s.kind != jkOther:
          kinds.add s.kind
      let first = if colour in {jcGrey, jcYCbCr}: jkJfif else: jkAdobe
      doAssert kinds == @[first, jkComment], "single segment readback"
    checkTables(opts, jsOk, "one valid segment")

block badSegments:
  for (label, raw) in [
    ("cut", @[0xFF'u8, 0xFE, 0, 4, 0x41]),
    ("JFIF", @[0xFF'u8, 0xE0, 0, 7, 74, 70, 73, 70, 0]),
    ("Adobe", @[0xFF'u8, 0xEE, 0, 7, 65, 100, 111, 98, 101]),
    ("DQT", @[0xFF'u8, 0xDB, 0, 3, 0x41]),
  ]:
    for (layout, colour, channels) in Models:
      var opts = JpegEncodeOptions(layout: layout, colour: colour)
      doAssert addComment(opts.segments, Comment) == jsOk,
        "valid segment before " & label
      opts.segments.add raw
      refused(opts, channels, label)

block segmentsAsDestination:
  var enc: JpegEncoder
  let pixels = samples(64)
  for reuse in [false, true]:
    var opts = JpegEncodeOptions(layout: jlGrey)
    doAssert addComment(opts.segments, Comment) == jsOk, "build destination prefix"
    let original = opts.segments
    doAssert enc.encode(reuse, pixels, opts.segments, opts) == jsOk,
      "write into segments"
    doAssert opts.segments[0 ..< original.len] == original,
      "segments destination prefix"
    let image = opts.segments[original.len .. ^1]
    doAssert peekJpeg(image).status == jsOk, "segments destination JPEG"
    var count = 0
    for segment in jpegSegments(image):
      if segment.kind == jkComment:
        inc count
        doAssert image[segment.whole] == original, "segments destination comment"
    doAssert count == 1, "segments destination comment count"

block outputSize:
  const
    Side = 128
    Reserve = (Side div 8) * (Side div 8) * BlockReserve + 2048
  var
    p: EncodePlan
    opts = JpegEncodeOptions(layout: jlGrey)
  doAssert addComment(opts.segments, Comment) == jsOk, "build size-limit metadata"
  let prefix = high(int) - Reserve - opts.segments.len
  doAssert planEncoding(opts, Side, Side, Side * Side, prefix, p) == jsOk,
    "metadata fits remaining output capacity"
  doAssert planEncoding(opts, Side, Side, Side * Side, prefix + 1, p) == jsTooLarge,
    "metadata exceeds remaining output capacity"
  doAssert planEncoding(opts, Side, Side, Side * Side, high(int), p) == jsTooLarge,
    "full destination cannot fit metadata"

proc fixture(name: string): seq[byte] =
  let text = readFile(currentSourcePath().parentDir / "data" / "meta" / name)
  result = @(text.toOpenArrayByte(0, text.high))

proc exifBody(data: seq[byte]): int =
  ## Where the TIFF block of the first Exif segment starts, or -1.
  result = -1
  for s in jpegSegments(data):
    if s.kind == jkExif:
      result = s.body.a
      break

proc kept(data: seq[byte]): seq[seq[byte]] =
  ## The whole metadata segments, in file order.
  for s in jpegSegments(data):
    if s.kind in {jkExif, jkXmp, jkXmpExtended, jkIcc, jkComment}:
      result.add data[s.whole]

proc quarterTurnPixels(source: JpegPicture): seq[byte] =
  ## EXIF orientation 6: display pixel (x, y) comes from (y, height - 1 - x).
  result = newSeq[byte](source.pixels.len)
  for y in 0 ..< source.width:
    for x in 0 ..< source.height:
      let
        src = ((source.height - 1 - x) * source.width + y) * source.channels
        dst = (y * source.height + x) * source.channels
      for c in 0 ..< source.channels:
        result[dst + c] = source.pixels[src + c]

proc rewritten(pixels: JpegPicture, data: seq[byte], turn: bool): seq[byte] =
  ## Writes `pixels` with the metadata of `data`, as a caller does.
  var opts = JpegEncodeOptions(quality: 90)
  doAssert copySegments(data, opts.segments) == jsOk, "copy"
  if turn:
    doAssert setOrientation(opts.segments, 1) == jsOk, "set upright"
  doAssert encodeJpeg(pixels.pixels, pixels.width, pixels.height, result, opts) == jsOk,
    "write copy"

proc checkRoundTrip(data: seq[byte], label: string) =
  let dir = createTempDir("jpeg-copy", "")
  defer:
    removeDir(dir)
  let
    sourcePath = dir / "source.jpg"
    copyPath = dir / "copy.jpg"
    barePath = dir / "bare.jpg"
  writeFile(sourcePath, data)
  let source = readJpeg(sourcePath)
  doAssert source.status == jsOk, label & " source decode"
  doAssert source.orientation == peekJpeg(data).info.orientation,
    label & " decoded source orientation"
  let
    exif = exifBody(data)
    expected = kept(data)
  for turn in [false, true]:
    let
      name = label & " turned=" & $turn
      pixels =
        if turn:
          upright(source)
        else:
          source
    if turn and source.orientation == 6:
      # The orientation 6 cases use the 24 by 16 camera fixture.
      doAssert (pixels.width, pixels.height) == (16, 24), name & " upright size"
      doAssert pixels.pixels == quarterTurnPixels(source), name & " upright pixels"
    let written = rewritten(pixels, data, turn)
    if turn and exif >= 0:
      # The orientation is the only value that may change.
      let
        valueOffset = 18 + (if data[exif] == byte('I'): 0 else: 1)
        at = exifBody(written) + valueOffset
      doAssert written[at] == 1, name & " orientation value"
      var restored = written
      restored[at] = data[exif + valueOffset]
      doAssert kept(restored) == expected, name & " metadata bytes"
    else:
      doAssert kept(written) == expected, name & " metadata bytes"
    var bare: seq[byte]
    let opts = JpegEncodeOptions(quality: 90)
    doAssert encodeJpeg(pixels.pixels, pixels.width, pixels.height, bare, opts) == jsOk,
      name & " plain write"
    writeFile(copyPath, written)
    writeFile(barePath, bare)
    let
      decoded = readJpeg(copyPath)
      orientation = if turn and exif >= 0: 1 else: source.orientation
    doAssert decoded.status == jsOk, name & " copy decode"
    doAssert decoded.orientation == orientation, name & " decoded copy orientation"
    var reference = readJpeg(barePath)
    doAssert reference.status == jsOk, name & " plain decode"
    if not turn:
      reference.orientation = source.orientation
    let
      shown = upright(decoded)
      wanted = upright(reference)
    doAssert (shown.width, shown.height) == (wanted.width, wanted.height),
      name & " size"
    doAssert shown.pixels == wanted.pixels, name & " shown once"

block copiedMetadata:
  let camera = fixture("camera.jpg")
  checkRoundTrip(camera, "camera")
  checkRoundTrip(fixture("motorola.jpg"), "motorola")
  # The camera fixture is little-endian, with its orientation first in IFD0.
  for orientation in 1 .. 8:
    var data = camera
    data[exifBody(data) + 18] = byte(orientation)
    doAssert peekJpeg(data).info.orientation == orientation, "patched orientation"
    checkRoundTrip(data, "orientation " & $orientation)
  var plain: seq[byte]
  doAssert encodeJpeg(samples(24 * 16 * 3), 24, 16, plain) == jsOk, "plain source"
  doAssert kept(plain).len == 0, "plain source has no metadata"
  checkRoundTrip(plain, "no metadata")
