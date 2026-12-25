## `readIccProfile`: chunks in any order, every way they can disagree, cut and
## damaged headers, the size limit, and `dst` kept on each refusal.
##
## Seen to fail with the count agreement check removed, with the walk stopped
## at the first complete profile, with the old `jsTooLarge` description, and with
## `jsRowState` moved in front of `jsBadMetadata` (the order of the older statuses).

import std/assertions
import nimJPEGio

const
  Soi = @[0xFF'u8, 0xD8]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  Eoi = @[0xFF'u8, 0xD9]

proc segment(marker: byte, payload: openArray[byte]): seq[byte] =
  let size = payload.len + 2
  result = @[0xFF'u8, marker, byte(size shr 8), byte(size and 0xFF)]
  result.add payload

proc iccSegment(rest: openArray[byte]): seq[byte] =
  var payload: seq[byte]
  for c in "ICC_PROFILE\0":
    payload.add byte(c)
  payload.add rest
  result = segment(0xE2, payload)

proc chunk(number, count: int, bytes: openArray[byte]): seq[byte] =
  iccSegment(@[byte(number), byte(count)] & @bytes)

proc stream(segments: varargs[seq[byte]]): seq[byte] =
  result = Soi
  for s in segments:
    result.add s
  result.add Scan

proc check(
    data: openArray[byte],
    status: JpegStatus,
    profile: seq[byte],
    label: string,
    maxBytes = 1 shl 24,
) =
  ## A refusal is checked with an empty `profile`: only the old bytes remain.
  var dst = @[7'u8, 8]
  let got = readIccProfile(data, dst, maxBytes)
  doAssert got == status, label & ": " & $got
  doAssert dst == @[7'u8, 8] & profile, label & ": dst"

proc refused(data: openArray[byte], status: JpegStatus, label: string) =
  check(data, status, @[], label)

let
  one = chunk(1, 2, [1'u8, 2, 3])
  two = chunk(2, 2, [4'u8, 5])
  whole = @[1'u8, 2, 3, 4, 5]

block found:
  check(stream(chunk(1, 1, [9'u8, 8])), jsOk, @[9'u8, 8], "one chunk")
  check(stream(one, two), jsOk, whole, "two chunks")
  check(stream(two, segment(0xFE, [65'u8]), one), jsOk, whole, "out of order")
  check(stream(one, chunk(2, 2, [])), jsOk, @[1'u8, 2, 3], "an empty chunk")

block manyChunks:
  var
    data = Soi
    expected: seq[byte]
  for i in countdown(255, 1):
    data.add chunk(i, 255, [byte(i), byte(255 - i)])
  for i in 1 .. 255:
    expected.add [byte(i), byte(255 - i)]
  data.add Scan
  check(data, jsOk, expected, "255 chunks")

block largest:
  var data = Soi
  let part = newSeq[byte](65_519)
  for i in 1 .. 255:
    data.add chunk(i, 255, part)
  data.add Scan
  check(data, jsOk, newSeq[byte](255 * 65_519), "the longest profile")

block limit:
  check(stream(one, two), jsOk, whole, "exactly maxBytes", maxBytes = 5)
  check(stream(one, two), jsTooLarge, @[], "one over maxBytes", maxBytes = 4)

block absent:
  refused(stream(), jsAbsent, "no profile")
  refused(stream(segment(0xE2, [1'u8, 1, 1])), jsAbsent, "another APP2")
  refused(Soi & Eoi, jsAbsent, "no scan, whole headers")
  refused(stream() & chunk(1, 1, [1'u8]), jsAbsent, "a chunk behind the scan header")

block badChunks:
  refused(stream(one), jsBadMetadata, "second missing")
  refused(stream(two), jsBadMetadata, "first missing")
  refused(stream(one, one, two), jsBadMetadata, "repeated")
  refused(stream(chunk(0, 2, [1'u8]), one, two), jsBadMetadata, "number 0")
  refused(stream(chunk(3, 2, [1'u8]), one, two), jsBadMetadata, "number above count")
  refused(stream(chunk(1, 0, [1'u8])), jsBadMetadata, "count 0")
  refused(stream(one, two, one), jsBadMetadata, "late duplicate")
  refused(
    stream(one, chunk(2, 3, [4'u8]), chunk(3, 3, [5'u8])), jsBadMetadata, "count grows"
  )
  # The last count alone would call the profile complete.
  refused(stream(chunk(1, 3, [1'u8]), two), jsBadMetadata, "count shrinks")
  # Nothing follows the identifier, not even a byte of the stream.
  refused(Soi & iccSegment([]), jsBadMetadata, "no number")
  # The byte behind this segment is 0xFF: read as a count of 255, it would fit.
  var shortFirst = @[iccSegment([1'u8])]
  for i in 2 .. 255:
    shortFirst.add chunk(i, 255, [1'u8])
  refused(stream(shortFirst), jsBadMetadata, "no count")
  refused(stream(chunk(1, 1, [])), jsBadMetadata, "no bytes")
  refused(Soi & one & Eoi, jsBadMetadata, "missing, whole headers without a scan")

block notJpeg:
  refused([], jsNotJpeg, "empty")
  refused(one, jsNotJpeg, "no SOI")

block cut:
  let data = stream(one, two)
  let complete = Soi.len + one.len + two.len
  for n in 2 ..< complete:
    refused(data[0 ..< n], jsTruncated, "cut at " & $n)
  for n in complete .. data.len:
    check(data[0 ..< n], jsOk, whole, "cut behind the profile at " & $n)
  refused(Soi, jsTruncated, "SOI alone")

block damaged:
  let bad = @[0xFF'u8, 0xE0, 0, 1]
  refused(stream(one, bad, two), jsBadMarker, "bad length inside the profile")
  refused(stream(bad), jsBadMarker, "bad length, no profile")
  refused(Soi & one & Soi, jsBadMarker, "a second SOI")
  check(stream(one, two, bad), jsOk, whole, "bad length behind the profile")
  # A fault in the chunks is reported even when the headers are damaged later.
  refused(Soi & one & one & bad, jsBadMetadata, "repeated, then damaged")

block emptyDst:
  var dst: seq[byte]
  doAssert readIccProfile(stream(one, two), dst) == jsOk and dst == whole, "empty dst"
  doAssert describe(jsTooLarge) ==
    "the picture, metadata or file exceeds the configured limit"
  doAssert describe(jsAbsent) == "the stream does not hold what was asked for"
  doAssert describe(jsBadMetadata) ==
    "the pieces of the metadata are missing, repeated or not valid"
  doAssert ord(jsAbsent) == ord(jsBadSize) + 1 and
    ord(jsBadMetadata) == ord(jsAbsent) + 1,
    "the older statuses keep their places; new ones come behind them"
