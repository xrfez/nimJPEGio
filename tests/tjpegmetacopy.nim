## Checks metadata replacement, framing, aliasing and preservation of JPEG samples.
## Seen to fail with frame, scan, marker, gap and replacement checks removed;
## with trailing bytes or private EXIF and thumbnails copied; with orientation or
## ICC dropped; with missing EOI refused; and with coded bytes changed or extra
## bytes appended. Copying directly into an aliased destination fails under ASan.
## Keeping fill before a final deleted comment without EOI made a second strip
## fail with jsTruncated. Treating the gap after a comment as scan data left fill
## behind when several final segments were removed. An off-by-one in the
## planned size makes the copy-size assertion fail.

import std/[assertions, os, random, strutils]
import nimJPEGio
import nimJPEGio/segmentwalk
import utils/jpegread

const
  Soi = @[0xFF'u8, 0xD8]
  Eoi = @[0xFF'u8, 0xD9]
  Frame = @[0xFF'u8, 0xC0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  DcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 0, 0]
  AcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 1, 63, 0]
  Entropy = @[0x37'u8, 0xFF, 0, 0x58, 0xFF, 0xFF, 0xD0, 0x7C]
  Image = Soi & Frame & Scan & Entropy & Eoi
  Prefix = @[0x7F'u8, 0x40, 0x9F]
  Jfif = "JFIF\0\x01\x02\x01\x01\x2c\0\xf0\0\0"
  Adobe = "Adobe\0\x64\x80\0\0\x01\0"
  Icc = "ICC_PROFILE\0"
  MetaDir = currentSourcePath().parentDir / "data" / "meta"

proc app(marker: int, payload: string): seq[byte] =
  let size = payload.len + 2
  result = @[0xFF'u8, byte(marker), byte(size shr 8), byte(size and 0xFF)]
  result.add payload.toOpenArrayByte(0, payload.high)

proc changed(data, segments: openArray[byte], label: string): seq[byte] =
  var dst = Prefix
  let status = replaceMetadata(data, dst, segments)
  doAssert status == jsOk, label & " replace status was " & $status
  doAssert dst[0 ..< Prefix.len] == Prefix, label & " destination prefix was altered"
  result = dst[Prefix.len .. ^1]

proc stripped(data: openArray[byte], label: string): seq[byte] =
  var dst = Prefix
  let status = stripMetadata(data, dst)
  doAssert status == jsOk, label & " strip status was " & $status
  doAssert dst[0 ..< Prefix.len] == Prefix, label & " destination prefix was altered"
  result = dst[Prefix.len .. ^1]

proc refusal(data: openArray[byte], expected: JpegStatus, label: string) =
  var dst = Prefix
  let replaced = replaceMetadata(data, dst, [])
  doAssert replaced == expected, label & " replace status was " & $replaced
  doAssert dst == Prefix, label & " replace altered the destination"
  let stripped = stripMetadata(data, dst)
  doAssert stripped == expected, label & " strip status was " & $stripped
  doAssert dst == Prefix, label & " strip altered the destination"

proc leadingEnd(data: openArray[byte]): int =
  result = Soi.len
  for segment in jpegSegments(data):
    if segment.marker notin {0xE0 .. 0xEF, 0xFE}:
      break
    result = segment.whole.b + 1

proc sameSamples(before, after: openArray[byte], label: string) =
  for opts in [JpegOptions(), Stored]:
    let
      source = decodeJpeg(before, opts)
      edited = decodeJpeg(after, opts)
    doAssert source.ok and edited.ok, label & " decode status was " & $edited.status
    doAssert edited.pixels == source.pixels, label & " decoded samples changed"
    doAssert edited.info.colour == source.info.colour and
      edited.info.inverted == source.info.inverted,
      label & " colour interpretation changed"

proc checkLastComment(data: seq[byte], name: string) =
  doAssert data[^2 .. ^1] == Eoi, name & " fixture lacks EOI"
  var finish = data.len - Eoi.len
  while data[finish - 1] == 0xFF:
    dec finish
  let
    scan = data[0 ..< finish]
    fill = @[0xFF'u8, 0xFF]
    comment = app(0xFE, "last comment")
  for (ending, suffix, description) in [
    (Eoi, fill & Eoi, " with EOI"), (@[], @[], " without EOI")
  ]:
    let
      label = name & description
      source = scan & fill & comment & ending
      once = stripped(source, label)
      replaced = changed(source, comment, label)
    doAssert stripped(once, label & " second") == once,
      label & " second strip changed bytes"
    doAssert changed(replaced, comment, label & " second") == replaced,
      label & " second replacement changed bytes"
    doAssert once == stripped(scan, label) & suffix, label & " unexpected strip suffix"
    doAssert replaced == changed(scan, comment, label) & suffix,
      label & " unexpected replacement suffix"

block pictures:
  let comment = app(0xFE, "new metadata")
  for name in [
    "grey_7x5_q75", "ycc420_7x5_q75", "ycc420_17x33_q16bit", "rgb_33x17_q90",
    "cmyk_17x9_q50", "ycck_32x24_q90", "enc_rst_fill_48x24", "enc_two_scans_33x20",
    "progressive_grey_64x48_rst3", "enc_prog_rst_420_48x24", "progressive_cmyk_32x24",
  ]:
    let
      data = fixture(name)
      boundary = leadingEnd(data)
      expected = data[0 ..< boundary] & comment & data[boundary .. ^1]
      edited = changed(data, comment, name)
    checkLastComment(data, name)
    sameSamples(data, edited, name)
    doAssert edited.len == data.len + comment.len, name & " planned size differs"
    doAssert edited == expected, name & " coded bytes or insertion position changed"
    doAssert stripped(data, name) == data,
      name & " stripping an untagged picture changed it"

  for progressive in [false, true]:
    let opts = JpegEncodeOptions(
      layout: jlGrey, sharedTables: true, huffman: jhStandard, progressive: progressive
    )
    var data, tableBytes: seq[byte] = @[]
    doAssert encodeJpeg([42'u8], 1, 1, data, opts) == jsOk
    checkLastComment(data, "abbreviated")
    doAssert writeJpegTables(opts, tableBytes) == jsOk
    var tables: JpegTables
    doAssert readJpegTables(tableBytes, tables) == jsOk
    let edited = changed(data, comment, "abbreviated")
    doAssert edited == Soi & comment & data[Soi.len .. ^1], "abbreviated coded bytes"
    doAssert stripped(edited, "abbreviated") == data, "abbreviated strip bytes"
    var before, after: array[1, byte]
    doAssert decodeJpeg(data, tables, before, Stored).status == jsOk,
      "abbreviated source decode"
    doAssert decodeJpeg(edited, tables, after, Stored).status == jsOk,
      "abbreviated edited decode"
    doAssert after == before, "abbreviated decoded samples"

block privacy:
  var sof = Frame
  sof[1] = 0xC2
  let
    gps = "lat=23.123,lon=15.987"
    camera = "camera-model-42"
    thumb = "preview-pixels"
    xmp = "private-xmp-packet"
    comment = "private-comment"
    jfifThumb = Jfif[0 ..^ 3] & "\x01\x01" & thumb
    privateBlocks =
      app(0xE1, "Exif\0\0" & gps & camera & thumb) &
      app(0xE1, "http://ns.adobe.com/xap/1.0/\0" & xmp) &
      app(0xE1, "http://ns.adobe.com/xmp/extension/\0" & xmp) &
      app(0xFE, comment & "\xff\xd9") & app(0xE0, "JFXX\0" & thumb) &
      app(0xE2, "MPF\0" & gps) & app(0xEB, "JP" & camera) & app(0xEF, camera)
    fill = @[0xFF'u8, 0xFF]
    data =
      Soi & app(0xE0, jfifThumb) & privateBlocks & fill & sof & app(0xE0, jfifThumb) &
      DcScan & Entropy & privateBlocks & app(0xEE, Adobe & gps) & app(0xE0, jfifThumb) &
      AcScan & Entropy & fill & Eoi & privateBlocks & Image
    replacements = app(0xFE, "public")
    expected =
      Soi & app(0xE0, Jfif) & replacements & fill & sof & app(0xE0, Jfif) & DcScan &
      Entropy & app(0xEE, Adobe) & app(0xE0, Jfif) & AcScan & Entropy & fill & Eoi
  let edited = changed(data, replacements, "private blocks")
  let shared = stripped(data, "private blocks")
  for output in [edited, shared]:
    var bytes = newString(output.len)
    for i, b in output:
      bytes[i] = char(b)
    for secret in [gps, camera, thumb, xmp, comment]:
      doAssert secret notin bytes, "private bytes survived: " & secret
  doAssert edited == expected,
    "colour headers, fill, entropy or replacement moved or changed"
  doAssert shared == changed(data, [], "empty replacement"),
    "strip and empty replacement differ"

block lateColour:
  let base = fixture("enc_prog_rst_420_48x24")
  var
    pos = Soi.len
    span: SegmentSpan
    scans = 0
  while scans < 2:
    doAssert nextSegment(base, pos, span) == jsOk and span.marker >= 0
    if span.marker == 0xDA:
      inc scans
  let
    first = base[0 ..< span.start]
    rest = base[span.start .. ^1]
    late = app(0xEE, Adobe & "tail") & app(0xEE, Adobe & "duplicate tail")
    data = first & late & rest
    expected = first & app(0xEE, Adobe) & app(0xEE, Adobe) & rest
    edited = stripped(data, "late Adobe markers")
  doAssert edited == expected, "duplicate late Adobe headers moved or changed"
  sameSamples(base, edited, "late Adobe markers")

block appearance:
  for (name, orientation) in [("camera.jpg", 6), ("motorola.jpg", 3)]:
    let data = readBytes(MetaDir / name)
    checkLastComment(data, name)
    let edited = stripped(data, name)
    let picture = decodeJpeg(edited)
    doAssert picture.info.orientation == orientation, name & " orientation was lost"
    doAssert picture.info.exifDensity.x == 0 and picture.info.exifDensity.y == 0,
      name & " private EXIF density survived"
    doAssert picture.info.density == peekJpeg(data).info.density, name & " JFIF density"
    sameSamples(data, edited, name)
    doAssert upright(picture).pixels == upright(decodeJpeg(data)).pixels,
      name & " display turn"
    var minimal, saved: seq[byte] = @[]
    doAssert setOrientation(minimal, orientation) == jsOk
    doAssert copySegments(edited, saved, {jkExif, jkXmp, jkXmpExtended, jkComment}) ==
      jsOk
    doAssert saved == minimal,
      name & " output EXIF was not minimal or extra metadata survived"
    var profile: seq[byte] = @[]
    if orientation == 6:
      doAssert readIccProfile(edited, profile) == jsOk, "complete ICC profile was lost"
      doAssert profile == readBytes(MetaDir / "camera.icc"), "profile bytes changed"
    else:
      doAssert readIccProfile(edited, profile) == jsAbsent, "unexpected profile"

  var uprightExif: seq[byte] = @[]
  doAssert setOrientation(uprightExif, 6) == jsOk
  doAssert setOrientation(uprightExif, 1) == jsOk
  doAssert stripped(Soi & uprightExif & Image[2 .. ^1], "upright EXIF") == Image,
    "upright orientation should not require EXIF"
  let a = app(0xE2, Icc & "\x01\x02a")
  let b = app(0xE2, Icc & "\x02\x02b")
  let profiles = [a, a & a, a & app(0xE2, Icc & "\x02\x03b"), app(0xE2, Icc)]
  for broken in profiles:
    let source = Soi & broken & Image[2 .. ^1]
    doAssert stripped(source, "damaged ICC chunk set") == Image, "damaged ICC survived"
  let shuffled = stripped(Soi & b & a & Image[2 .. ^1], "out-of-order ICC chunks")
  var profile: seq[byte] = @[]
  doAssert readIccProfile(shuffled, profile) == jsOk and profile == @[97'u8, 98],
    "ICC chunks were not assembled in numerical order"

  var turned: seq[byte] = @[]
  doAssert setOrientation(turned, 6) == jsOk
  let unreadable = app(0xE1, "Exif\0\0bad TIFF")
  doAssert stripped(Soi & unreadable & turned & Image[2 .. ^1], "first EXIF counts") ==
    Image, "orientation from a later EXIF segment survived"
  doAssert stripped(Image[0 ..^ 3] & turned & a & b & Eoi, "late orientation and ICC") ==
    Image, "orientation or ICC from after the first scan survived"

block missingEndMarker:
  let
    scan = Image[0 ..^ 3]
    fill = @[0xFF'u8]
    lastApp = app(0xEF, "private")
    lastComment = app(0xFE, "comment")
    trailer = @[0x41'u8, 0x42, 0x43]
  for data in [scan, scan & trailer, scan & @[0xFF'u8, 0]]:
    for tail in [fill & lastApp, fill & lastComment & fill & lastApp]:
      doAssert stripped(data & tail, "final APP") == data,
        "strip left fill or lost scan bytes"
      doAssert changed(data & tail, [], "final APP") == data,
        "replace left fill or lost scan bytes"
    doAssert stripped(data, "unmarked bytes") == data
    doAssert changed(data, [], "unmarked bytes") == data
  refusal(scan & fill & fill, jsTruncated, "unterminated fill")
  refusal(scan & lastComment & fill, jsTruncated, "cut marker after COM")
  refusal(scan & lastApp & trailer, jsBadMarker, "junk outside final scan")
  let
    header = Soi & Frame & Scan[0 ..^ 2] & @[0xFF'u8]
    adobe = scan & fill & app(0xEE, Adobe[0 ..^ 2] & "\xff")
  for data in [header, adobe]:
    doAssert stripped(data & fill & lastComment, "header ending in FF") == data
    doAssert changed(data & fill & lastComment, [], "header ending in FF") == data

block framing:
  refusal([], jsNotJpeg, "empty source")
  refusal(Eoi & Image, jsNotJpeg, "SOI at nonzero offset")
  refusal(Soi & Eoi, jsNoFrame, "EOI without frame")
  refusal(Soi & Frame & Eoi, jsNoScan, "EOI without scan")
  refusal(Soi & Scan & Eoi, jsNoFrame, "SOS without frame")
  refusal(Soi & Frame & app(0xDA, ""), jsBadScan, "empty scan at EOF")
  refusal(Soi & Frame & Frame & Scan & Eoi, jsBadFrame, "duplicate frame")
  refusal(Soi & app(0xC0, "short") & Scan & Eoi, jsBadFrame, "short frame")
  refusal(
    Soi & app(0xC0, "\x08\0\x01\0\x01\x01") & Scan & Eoi,
    jsBadFrame,
    "inconsistent frame length",
  )
  for (offset, value, status, label) in [
    (4, 12'u8, jsPrecision, "12-bit frame"),
    (6, 0'u8, jsDnl, "zero height"),
    (8, 0'u8, jsBadFrame, "zero width"),
    (9, 0'u8, jsComponents, "no components"),
    (9, 2'u8, jsBadFrame, "two components in the length of one"),
    (9, 5'u8, jsComponents, "five components"),
  ]:
    var sof = Frame
    sof[offset] = value
    refusal(Soi & sof & Scan & Eoi, status, label)
  for (broken, label) in [
    (app(0xDA, ""), "empty scan"),
    (app(0xDA, "\0\0\0\0"), "zero scan components"),
    (app(0xDA, "\x02\x01\0\x02\0\0\x3f\0"), "too many scan components"),
    (app(0xDA, "\x01\0\0\0\0"), "inconsistent scan length"),
  ]:
    refusal(Soi & Frame & broken & Eoi, jsBadScan, label)
  for (broken, label) in [
    (Soi, "nested SOI"),
    (@[0xFF'u8, 0x01], "TEM"),
    (app(0x02, ""), "reserved marker"),
    (app(0xF0, ""), "reserved extension"),
    (@[0xFF'u8, 0xD0], "restart outside scan"),
    (app(0xDD, "\0"), "wrong DRI length"),
    (@[0xFF'u8, 0xFE, 0, 1], "invalid segment length"),
    (@[0x21'u8], "junk outside scan"),
    (@[0xFF'u8, 0], "stuffing outside scan"),
  ]:
    refusal(Soi & broken & Image[2 .. ^1], jsBadMarker, label)
  for (marker, status) in [
    (0xC9, jsArithmetic), (0xC3, jsLossless), (0xC5, jsHierarchical), (0xDC, jsDnl)
  ]:
    refusal(
      Soi & app(marker, "") & Image[2 .. ^1], status, "unsupported marker " & $marker
    )
  refusal(Soi & app(0xE0, "JFIF\0") & Image[2 .. ^1], jsBadMetadata, "short JFIF")
  refusal(Soi & app(0xEE, "Adobe") & Image[2 .. ^1], jsBadMetadata, "short Adobe")
  let endOfScan = Image[0 ..< Image.len - Eoi.len]
  doAssert changed(endOfScan, [], "missing EOI") == endOfScan, "missing EOI was added"
  doAssert stripped(endOfScan & app(0xFE, "last comment"), "missing EOI with COM") ==
    endOfScan, "COM before missing EOI survived"
  for (suffix, label) in [
    (@[0xFF'u8], "cut marker"),
    (@[0xFF'u8, 0xFE, 0], "cut length"),
    (@[0xFF'u8, 0xFE, 0, 3], "cut body"),
  ]:
    refusal(endOfScan & suffix, jsTruncated, label)
  refusal(Soi & Frame, jsTruncated, "EOF before scan")
  refusal(Soi & Frame & @[0xFF'u8], jsTruncated, "cut marker outside scan")
  refusal(Soi & @[0'u8, 0xFF, 0xFE], jsBadMarker, "junk before cut marker")
  let dri = app(0xDD, "\0\x01")
  let framed = Soi & Frame & dri & Scan & Entropy & Eoi
  doAssert changed(framed, [], "DRI") == framed, "restart interval changed"

block replacements:
  let comment = app(0xFE, "kept")
  for (extra, label) in [
    (app(0xE0, Jfif), "JFIF"),
    (app(0xEE, Adobe), "Adobe"),
    (Eoi, "EOI"),
    (comment[0 ..^ 2], "cut comment"),
    (comment & @[0x7F'u8], "trailing junk"),
    (@[0xFF'u8] & comment, "marker fill"),
    (@[0'u8] & comment, "leading junk"),
  ]:
    var dst = Prefix
    doAssert replaceMetadata(Image, dst, extra) == jsBadMetadata,
      "invalid replacement accepted: " & label
    doAssert dst == Prefix, "invalid replacement altered destination: " & label

block aliasing:
  let
    comment = app(0xFE, repeat("replacement", 4000))
    original = Prefix & Image & comment
    expect = Soi & comment & Image[2 .. ^1]
  var dst = original
  doAssert replaceMetadata(
    dst.toOpenArray(Prefix.len, Prefix.len + Image.high),
    dst,
    dst.toOpenArray(Prefix.len + Image.len, dst.high),
  ) == jsOk, "data and segments alias"
  doAssert dst == original & expect, "aliased append corrupted bytes"
  dst = original
  doAssert stripMetadata(dst.toOpenArray(Prefix.len, dst.high), dst) == jsOk,
    "strip alias"
  doAssert dst == original & Image, "aliased strip corrupted bytes"
  dst = original
  doAssert replaceMetadata(
    dst.toOpenArray(Prefix.len, dst.high), dst, dst.toOpenArray(0, Prefix.high)
  ) == jsBadMetadata, "aliased refusal status"
  doAssert dst == original, "aliased refusal altered destination"
  dst = @[]
  doAssert replaceMetadata(Image, dst, comment) == jsOk and dst == expect,
    "empty replacement destination"
  dst = @[]
  doAssert stripMetadata(Image, dst) == jsOk and dst == Image, "empty strip destination"

proc checkBounds(data, replacements: openArray[byte], label: string) =
  var dst = Prefix
  let status = replaceMetadata(data, dst, replacements)
  if status == jsOk:
    doAssert dst.len - Prefix.len <= data.len + replacements.len,
      label & " oversized output"
    doAssert dst[0 ..< Prefix.len] == Prefix, label & " changed destination prefix"
  else:
    doAssert dst == Prefix, label & " changed destination on refusal"

proc checkStripBounds(data: openArray[byte], label: string) =
  var dst = Prefix
  let status = stripMetadata(data, dst)
  if status == jsOk:
    doAssert dst.len - Prefix.len <= data.len, label & " oversized strip"
    doAssert dst[0 ..< Prefix.len] == Prefix,
      label & " strip changed destination prefix"
  else:
    doAssert dst == Prefix, label & " strip changed destination on refusal"

block cutsAndDamage:
  let
    metadata = app(0xE1, "Exif\0\0broken TIFF") & app(0xFE, "\xff\xd9 in a body")
    data = Soi & metadata & Image[2 .. ^1]
    eoiStart = data.len - Eoi.len
    entropyStart = eoiStart - Entropy.len
    replacement = app(0xED, "valid replacement")
  for n in 0 .. data.len:
    let label = "prefix ending at " & $n
    let expected =
      if n < Soi.len:
        jsNotJpeg
      elif n < entropyStart or
        n in [entropyStart + 2, entropyStart + 5, entropyStart + 6, eoiStart + 1]:
        jsTruncated
      else:
        jsOk
    if expected == jsOk:
      let endOfPicture = n - metadata.len
      doAssert stripped(data.toOpenArray(0, n - 1), label) == Image[0 ..< endOfPicture],
        label & " stripped prefix differs"
    else:
      refusal(data.toOpenArray(0, n - 1), expected, label)
    checkBounds(data.toOpenArray(0, n - 1), replacement, label)

  for picture in [readBytes(MetaDir / "camera.jpg"), fixture("enc_prog_rst_420_48x24")]:
    for n in 0 .. picture.len:
      let label = "fixture of " & $picture.len & " bytes cut at " & $n
      checkBounds(picture.toOpenArray(0, n - 1), replacement, label)
      checkStripBounds(picture.toOpenArray(0, n - 1), label)

  var rng = initRand(1945)
  for i in 0 ..< 500:
    var damaged = data[0 ..< rng.rand(data.len)]
    for _ in 0 ..< rng.rand(5):
      if damaged.len > 0:
        damaged[rng.rand(damaged.high)] = byte(rng.rand(255))
    var randomSegments = newSeq[byte](rng.rand(48))
    for b in randomSegments.mitems:
      b = byte(rng.rand(255))
    let label = "damage case " & $i
    checkBounds(damaged, replacement, label)
    checkBounds(damaged, randomSegments, label & " with random replacement")
    checkStripBounds(damaged, label)
