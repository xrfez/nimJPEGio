## Metadata builder limits, append order, round trips and encoder framing checks.
## Seen to fail with the marker, size, empty ICC and framing checks removed,
## with bytes appended on a refusal, and with changed segment prefixes, lengths,
## append order and ICC numbering.

import std/[assertions, random]
import nimJPEGio/[metadata, segmentbuild, segmentwalk, types]

const
  Soi = @[0xFF'u8, 0xD8]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  Existing = @[0xFF'u8, 0xFE, 0, 5, 7, 0xFF, 8]
  ChunkSize = 65_519

type AddPayload = proc(segments: var seq[byte], payload: openArray[byte]): JpegStatus {.
  nimcall, raises: []
.}

proc bytes(text: string): seq[byte] =
  result = @[]
  for c in text:
    result.add byte(c)

proc patterned(size: int): seq[byte] =
  result = newSeq[byte](size)
  for i in 0 ..< size:
    result[i] = byte(i mod 256)

proc frame(marker: int, payload: openArray[byte]): seq[byte] =
  let size = payload.len + 2
  result = @[0xFF'u8, byte(marker), byte(size div 256), byte(size mod 256)]
  result.add payload

proc addApp(
    segments: var seq[byte], payload: openArray[byte]
): JpegStatus {.raises: [].} =
  result = addSegment(segments, 0xEF, payload)

proc checkSingle(
    segments: seq[byte],
    marker: int,
    kind: JpegSegmentKind,
    identifier: string,
    payload: openArray[byte],
    label: string,
) =
  let expected = frame(marker, bytes(identifier) & @payload)
  doAssert segments == Existing & expected, label & " framing and append"
  let data = Soi & segments & Scan
  var walked = 0
  for s in jpegSegments(data):
    inc walked
    if walked == 2:
      doAssert s.marker == marker and s.kind == kind, label & " marker and kind"
      doAssert data[s.whole] == expected, label & " whole segment"
      doAssert data[s.body] == @payload, label & " payload"
  doAssert walked == 3, label & " segment count"

block builders:
  let cases = [
    ("raw", AddPayload(addApp), 0xEF, jkOther, "", 65_533),
    ("Exif", addExif, 0xE1, jkExif, "Exif\0\0", 65_527),
    ("XMP", addXmp, 0xE1, jkXmp, "http://ns.adobe.com/xap/1.0/\0", 65_502),
    ("comment", addComment, 0xFE, jkComment, "", 65_533),
  ]
  for (label, add, marker, kind, id, limit) in cases:
    let input = patterned(limit + 1)
    var segments = Existing
    doAssert add(segments, []) == jsOk, label & " empty payload"
    checkSingle(segments, marker, kind, id, [], label & " empty payload")
    segments = Existing
    doAssert add(segments, input.toOpenArray(0, limit - 1)) == jsOk,
      label & " size limit"
    checkSingle(segments, marker, kind, id, input.toOpenArray(0, limit - 1), label)
    let before = segments
    doAssert add(segments, input) == jsTooLarge, label & " one byte over limit"
    doAssert segments == before, label & " oversized append changed segments"

block rawMarkers:
  for marker in 0 .. 255:
    var segments = Existing
    let status = addSegment(segments, marker, [0xFF'u8, 0xD9])
    let label = "raw marker " & $marker
    case marker
    of 0xE0 .. 0xEF:
      doAssert status == jsOk, label
      checkSingle(segments, marker, jkOther, "", [0xFF'u8, 0xD9], label)
    of 0xFE:
      doAssert status == jsOk, label
      checkSingle(segments, marker, jkComment, "", [0xFF'u8, 0xD9], label)
    else:
      doAssert status == jsBadMarker, label
      doAssert segments == Existing, label & " refused append changed segments"
  for marker in [low(int), -1, 256, high(int)]:
    var segments = Existing
    doAssert addSegment(segments, marker, []) == jsBadMarker,
      "out-of-byte marker " & $marker
    doAssert segments == Existing, "out-of-byte marker changed segments"

proc checkIcc(segments: seq[byte], profile: openArray[byte], count: int) =
  doAssert validateSegments(segments) == jsOk, "valid ICC segments"
  let data = Soi & segments & Scan
  var
    number = 0
    pos = 0
    segmentEnd = Soi.len
  for s in jpegSegments(data):
    doAssert s.whole.a == segmentEnd, "ICC segment framing"
    segmentEnd = s.whole.b + 1
    case s.kind
    of jkComment:
      doAssert number == 0 and data[s.whole] == Existing, "ICC append order"
    of jkIcc:
      inc number
      let size = min(ChunkSize, profile.len - pos)
      doAssert s.marker == 0xE2 and s.body.len == size + 2, "ICC chunk size"
      doAssert data[s.body.a] == byte(number), "ICC chunk number"
      doAssert data[s.body.a + 1] == byte(count), "ICC chunk count field"
      doAssert data.toOpenArray(s.body.a + 2, s.body.b) ==
        profile.toOpenArray(pos, pos + size - 1), "ICC chunk bytes"
      pos += size
    else:
      doAssert s.marker == 0xDA, "unexpected segment in ICC stream"
  doAssert number == count and pos == profile.len, "ICC profile length and chunk count"
  doAssert segmentEnd == data.len, "ICC stream walked whole"
  var decoded = @[3'u8, 4]
  doAssert readIccProfile(data, decoded) == jsOk, "read built ICC profile"
  doAssert decoded.toOpenArray(2, decoded.high) == profile, "joined ICC bytes"

block iccLimits:
  var segments = Existing
  doAssert addIccProfile(segments, []) == jsBadMetadata, "empty ICC profile"
  doAssert segments == Existing, "empty ICC append changed segments"
  let profile = patterned(255 * ChunkSize + 1)
  for (size, count) in [
    (1, 1), (ChunkSize, 1), (ChunkSize + 1, 2), (255 * ChunkSize, 255)
  ]:
    segments = Existing
    doAssert addIccProfile(segments, profile.toOpenArray(0, size - 1)) == jsOk,
      "ICC size " & $size
    checkIcc(segments, profile.toOpenArray(0, size - 1), count)
  segments = Existing
  doAssert addIccProfile(segments, profile) == jsTooLarge, "ICC requires 256 chunks"
  doAssert segments == Existing, "oversized ICC append changed segments"

proc checkWhole(segments: seq[byte]) =
  doAssert validateSegments(segments) == jsOk, "valid segments"
  let data = Soi & segments & Scan
  var pos = Soi.len
  for s in jpegSegments(data):
    doAssert s.whole.a == pos, "walker skipped bytes"
    pos = s.whole.b + 1
    if s.marker == 0xDA:
      doAssert s.whole.a == Soi.len + segments.len,
        "walker stopped before end of segments"
  doAssert pos == data.len, "walker missed the scan"

block framing:
  checkWhole(@[])
  let second = frame(0xE0, [0xFF'u8, 0, 0xFF, 0xD8])
  let both = Existing & second
  checkWhole(both)
  for cut in 1 ..< both.len:
    let prefix = both[0 ..< cut]
    if cut == Existing.len:
      checkWhole(prefix)
    else:
      doAssert validateSegments(prefix) == jsBadMetadata, "cut segment at " & $cut
  for gap in [@[7'u8], @[0xFF'u8], @[0xFF'u8, 0]]:
    doAssert validateSegments(Existing & gap & second) == jsBadMetadata,
      "bytes between segments"
    doAssert validateSegments(gap & second) == jsBadMetadata,
      "bytes before first segment"
    doAssert validateSegments(Existing & gap) == jsBadMetadata,
      "bytes after last segment"
  for length in [0'u8, 1, 3, 5]:
    doAssert validateSegments([0xFF'u8, 0xFE, 0, length, 1, 2]) == jsBadMetadata,
      "invalid segment length " & $length

block kinds:
  let jfif = bytes("JFIF\0") & @[1'u8, 1, 0, 0, 1, 0, 1, 0, 0]
  let adobe = bytes("Adobe") & @[0'u8, 100, 0, 0, 0, 0, 0]
  for (marker, body) in [(0xE0, jfif), (0xEE, adobe)]:
    doAssert validateSegments(Existing & frame(marker, body)) == jsBadMetadata,
      "encoder-owned metadata " & $marker
    doAssert validateSegments(frame(marker, body[0 ..< 5])) == jsBadMetadata,
      "encoder-owned identifier " & $marker
    checkWhole(frame(marker, body[0 ..< 4]))
    checkWhole(frame(0xEF, body))
  for (marker, kind, id) in [
    (0xE3, jkOther, ""),
    (0xE1, jkExif, "Exif\0\0"),
    (0xE1, jkXmp, "http://ns.adobe.com/xap/1.0/\0"),
    (0xE1, jkXmpExtended, "http://ns.adobe.com/xmp/extension/\0"),
    (0xE2, jkIcc, "ICC_PROFILE\0"),
    (0xFE, jkComment, ""),
  ]:
    let segments = frame(marker, bytes(id))
    checkWhole(segments)
    for s in jpegSegments(Soi & segments & Scan):
      if s.marker != 0xDA:
        doAssert s.kind == kind, "test metadata kind " & $kind
  for marker in 0 .. 255:
    let segments = frame(marker, [])
    case marker
    of 0xE0 .. 0xEF, 0xFE:
      checkWhole(segments)
    else:
      doAssert validateSegments(segments) == jsBadMetadata,
        "non-metadata marker " & $marker

block mixed:
  var segments = Existing
  doAssert addExif(segments, [1'u8]) == jsOk
  doAssert addXmp(segments, [2'u8]) == jsOk
  doAssert addIccProfile(segments, [3'u8]) == jsOk
  doAssert addComment(segments, [4'u8]) == jsOk
  checkWhole(segments)
  var kinds: seq[JpegSegmentKind] = @[]
  for s in jpegSegments(Soi & segments & Scan):
    kinds.add s.kind
  doAssert kinds == @[jkComment, jkExif, jkXmp, jkIcc, jkComment, jkOther],
    "mixed append order"

block randomBytes:
  var rng = initRand(0x5E6)
  for i in 0 ..< 2_000:
    var bytes = newSeq[byte](rng.rand(64))
    for b in bytes.mitems:
      b = byte(rng.rand(255))
    let data =
      case i mod 3
      of 0:
        bytes
      of 1:
        Existing & frame(0xEF, bytes)
      else:
        Existing & bytes
    case validateSegments(data)
    of jsOk:
      checkWhole(data)
    of jsBadMetadata:
      doAssert i mod 3 != 1, "framed random payload rejected"
    else:
      doAssert false, "unexpected validation status for random bytes"
