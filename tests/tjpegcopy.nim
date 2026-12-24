## Metadata copying preserves segment bytes and order, checks framing and limits,
## and leaves the destination intact on refusal.
## Seen to fail with copying stubbed out, with the marker and kind checks
## removed, with framing errors ignored or checked past the scan, with the size
## check or defaults changed, and with the first byte of each marker dropped.

import std/[assertions, os, random]
import nimJPEGio/[metadata, segmentbuild, segmentwalk, types]

const
  Soi = @[0xFF'u8, 0xD8]
  Eoi = @[0xFF'u8, 0xD9]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  Empty: seq[byte] = @[]
  EmptyComment = @[0xFF'u8, 0xFE, 0, 2]
  Existing = @[0xFF'u8, 0xFE, 0, 3, 0x42]
  DefaultKinds = {jkExif, jkXmp, jkXmpExtended, jkIcc, jkComment}

proc frame(marker: byte, payload: openArray[byte]): seq[byte] =
  let size = payload.len + 2
  result = @[0xFF'u8, marker, byte(size shr 8), byte(size and 0xFF)]
  result.add payload

proc frame(marker: byte, payload: string): seq[byte] =
  result = frame(marker, payload.toOpenArrayByte(0, payload.high))

proc check(
    data: openArray[byte],
    expectedStatus: JpegStatus,
    appended: seq[byte],
    label: string,
    kinds = DefaultKinds,
    maxBytes = 1 shl 24,
) =
  for initial in [Empty, Existing]:
    var segments = initial
    let status = copySegments(data, segments, kinds, maxBytes)
    doAssert status == expectedStatus, label & " status was " & $status
    doAssert segments == initial & appended, label & " destination bytes"
    doAssert validateSegments(segments) == jsOk, label & " invalid encoder metadata"

block framing:
  let comment = frame(0xFE, "kept")
  check([], jsNotJpeg, Empty, "empty input")
  check([0xFF'u8], jsNotJpeg, Empty, "cut SOI")
  check(Eoi & comment, jsNotJpeg, Empty, "wrong SOI")
  check(Soi & Eoi & comment, jsOk, Empty, "no metadata before EOI")
  check(Soi & comment & Eoi & Soi, jsOk, comment, "EOI closes headers")
  check(Soi & comment & Scan & Soi & EmptyComment, jsOk, comment, "scan closes headers")
  let gap = @[0x12'u8, 0xFF, 0, 0x34, 0xFF, 0xFF]
  check(
    Soi & gap & comment & gap & EmptyComment & gap & Eoi,
    jsOk,
    comment & EmptyComment,
    "fill and stray bytes",
  )
  for (suffix, expected, label) in [
    (Empty, jsTruncated, "cut between segments"),
    (@[0xFF'u8], jsTruncated, "cut marker"),
    (@[0xFF'u8, 0xE1, 0], jsTruncated, "cut length"),
    (@[0xFF'u8, 0xE1, 0, 4, 1], jsTruncated, "cut payload"),
    (Scan[0 ..^ 2], jsTruncated, "cut scan header"),
    (@[0xFF'u8, 0xFE, 0, 0], jsBadMarker, "zero marker length"),
    (@[0xFF'u8, 0xFE, 0, 1], jsBadMarker, "one-byte marker length"),
    (Soi, jsBadMarker, "second SOI"),
  ]:
    let data = Soi & comment & suffix
    var profile: seq[byte] = @[]
    doAssert readIccProfile(data, profile) == expected, label & " ICC framing status"
    check(data, expected, Empty, label)
    check(data, expected, Empty, label & " with no kinds", kinds = {})
    check(data, expected, Empty, label & " over budget", maxBytes = 0)

block selection:
  let
    jfif = frame(0xE0, "JFIF\0\x01\x01\0\0\x01\0\x01\0\0")
    adobe = frame(0xEE, "Adobe\0\x64\0\0\0\0\0")
    exif = frame(0xE1, "Exif\0\0II")
    xmp = frame(0xE1, "http://ns.adobe.com/xap/1.0/\0test")
    extended = frame(0xE1, "http://ns.adobe.com/xmp/extension/\0extended")
    icc = frame(0xE2, "ICC_PROFILE\0\x02\x02B")
    firstIcc = frame(0xE2, "ICC_PROFILE\0\x01\x02A")
    app0 = frame(0xE0, "JFXX\0")
    app15 = frame(0xEF, "private")
    mpf = frame(0xE2, "MPF\0")
    c2pa = frame(0xEB, "JP")
    tables = frame(0xDB, "table") & frame(0xC4, "table")
    sof = frame(0xC0, "frame")
    standalone = @[0xFF'u8, 0x01, 0xFF, 0xD3]
    data =
      Soi & jfif & app0 & icc & mpf & exif & tables & adobe & standalone & xmp & sof &
      c2pa & extended & firstIcc & app15 & EmptyComment & Scan
    defaults = icc & exif & xmp & extended & firstIcc & EmptyComment
    other = app0 & mpf & c2pa & app15
  var segments: seq[byte] = @[]
  doAssert copySegments(data, segments) == jsOk, "default selection status"
  doAssert segments == defaults, "default selection bytes and file order"
  doAssert validateSegments(segments) == jsOk, "default selection encoder metadata"
  check(data, jsOk, other, "unknown APPn selection", kinds = {jkOther})
  check(
    data, jsOk, other & EmptyComment, "APPn and COM only", kinds = {jkOther, jkComment}
  )
  check(data, jsOk, Empty, "empty kind selection", kinds = {}, maxBytes = 0)
  check(
    Soi & tables & sof & standalone & Scan,
    jsOk,
    Empty,
    "nonmetadata only",
    kinds = {jkOther},
    maxBytes = 0,
  )
  check(Soi & jfif & adobe & Scan, jsOk, Empty, "no chosen kind present", maxBytes = 0)
  for kind in [jkJfif, jkAdobe]:
    check(data, jsBadMetadata, Empty, $kind & " selected", kinds = {kind, jkComment})
    check(
      Soi & Eoi, jsBadMetadata, Empty, $kind & " selected but absent", kinds = {kind}
    )
    check(
      [],
      jsBadMetadata,
      Empty,
      $kind & " before SOI and limit",
      kinds = {kind},
      maxBytes = -1,
    )
    check(
      Soi & EmptyComment,
      jsBadMetadata,
      Empty,
      $kind & " before framing and limit",
      kinds = {kind},
      maxBytes = -1,
    )

block limits:
  let comment = frame(0xFE, "comment")
  let data = Soi & comment & frame(0xEF, "skipped") & EmptyComment & Scan
  let expected = comment & EmptyComment
  check(data, jsOk, expected, "exact budget", maxBytes = expected.len)
  check(data, jsTooLarge, Empty, "one byte under budget", maxBytes = expected.len - 1)
  check(data, jsTooLarge, Empty, "zero budget", maxBytes = 0)
  check(data, jsTooLarge, Empty, "negative budget", maxBytes = -1)
  check(Soi & Eoi, jsTooLarge, Empty, "negative budget with no bytes", maxBytes = -1)
  check([], jsNotJpeg, Empty, "SOI before limit", maxBytes = -1)
  check(
    Soi & EmptyComment & Scan,
    jsOk,
    EmptyComment,
    "empty comment counts its framing",
    maxBytes = 4,
  )
  var payload = newSeq[byte](65_533)
  for i in 0 ..< payload.len:
    payload[i] = byte(i and 0xFF)
  let largest = frame(0xFE, payload)
  check(Soi & largest & Eoi, jsOk, largest, "largest segment", maxBytes = largest.len)

  var largeHeader = Soi
  for i in 1 .. 256:
    largeHeader.add largest
  largeHeader.add Eoi
  var segments = Existing
  doAssert copySegments(largeHeader, segments) == jsTooLarge, "default budget is 16 MiB"
  doAssert segments == Existing, "default budget refusal changed destination"

proc fixture(name: string): seq[byte] =
  let jpeg = readFile(currentSourcePath.parentDir / "data" / "meta" / name)
  result = @(jpeg.toOpenArrayByte(0, jpeg.high))

proc checkFixture(
    data: openArray[byte], name: string, kinds: seq[JpegSegmentKind]
): int =
  var segments: seq[byte] = @[]
  doAssert copySegments(data, segments) == jsOk, name & " copy status"
  doAssert validateSegments(segments) == jsOk, name & " invalid encoder metadata"
  var
    copied = 0
    found: seq[JpegSegmentKind] = @[]
  result = 0
  for s in jpegSegments(data):
    if s.marker == 0xDA:
      result = s.whole.b + 1
    if s.kind in DefaultKinds:
      found.add s.kind
      let past = copied + s.whole.len
      doAssert past <= segments.len, name & " missing bytes for " & $s.kind
      doAssert segments.toOpenArray(copied, past - 1) ==
        data.toOpenArray(s.whole.a, s.whole.b), name & " source bytes for " & $s.kind
      copied = past
  doAssert found == kinds and copied == segments.len, name & " segment kinds and count"
  doAssert result > 0, name & " first scan header"

block fixtures:
  let camera = fixture("camera.jpg")
  let headerEnd =
    checkFixture(camera, "camera.jpg", @[jkExif, jkXmp, jkIcc, jkIcc, jkComment])
  discard checkFixture(fixture("motorola.jpg"), "motorola.jpg", @[jkExif])
  for cut in 0 ..< headerEnd:
    let expected = if cut < Soi.len: jsNotJpeg else: jsTruncated
    check(
      camera.toOpenArray(0, cut - 1),
      expected,
      Empty,
      "camera header cut " & $cut,
      kinds = DefaultKinds + {jkOther},
    )
  var complete: seq[byte] = @[]
  doAssert copySegments(camera, complete) == jsOk, "complete camera status"
  check(camera.toOpenArray(0, headerEnd - 1), jsOk, complete, "complete camera header")

  var rng = initRand(34739)
  var altered = camera
  for trial in 0 ..< 4096:
    let
      at = rng.rand(headerEnd - 1)
      original = altered[at]
      label = "camera header change " & $trial & " at " & $at
    altered[at] = original xor byte(rng.rand(1 .. 255))
    for initial in [Empty, Existing]:
      var segments = initial
      let status = copySegments(altered, segments, DefaultKinds + {jkOther})
      doAssert status in {jsOk, jsNotJpeg, jsTruncated, jsBadMarker}, label & " status"
      doAssert validateSegments(segments) == jsOk, label & " invalid encoder metadata"
      if status != jsOk:
        doAssert segments == initial, label & " changed destination on failure"
    altered[at] = original
