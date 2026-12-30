## Reads JPEG marker framing and names the format of a stream from its first bytes.
## Imports `tables` and `types`.

from std/strutils import Letters, Whitespace
import ./[tables, types]

{.push raises: [].}

type SegmentSpan* = object
  marker*: int ## -1 when the search reaches the end of the data.
  start*: int ## The final 0xFF before the marker code.
  a*, b*: int ## Payload bounds, with an exclusive end.

func hasSoi(data: openArray[byte]): bool =
  ## Returns whether the stream starts with a start-of-image marker.
  if data.len >= 2:
    result = data[0] == 0xFF and data[1] == 0xD8

func matches(data: openArray[byte], start: int, signature: string): bool =
  if start + signature.len <= data.len:
    for i, c in signature:
      if data[start + i] != byte(c):
        return false
    result = true

proc nextMarker(data: openArray[byte], pos, start: var int): int =
  ## Advances past the next marker, skipping stray bytes, fill and stuffed zeros.
  var p = pos
  result = -1
  while p < data.len and result < 0:
    if data[p] == 0xFF:
      while p < data.len and data[p] == 0xFF:
        inc p
      if p < data.len:
        let m = int(data[p])
        inc p
        if m != 0:
          start = p - 2
          result = m
    else:
      inc p
  pos = p

func reservedMarker(marker: int): bool {.inline.} =
  marker in {0x02 .. 0xBF, 0xC8}

proc nextSegment*(
    data: openArray[byte], pos: var int, span: var SegmentSpan
): JpegStatus =
  ## Reads one marker and its payload from a cursor in 0..data.len. End of input
  ## and markers without a length have empty payloads. The marker is available
  ## even if the length or payload is cut, so callers can reject it first.
  span.marker = nextMarker(data, pos, span.start)
  span.a = pos
  span.b = pos
  result = jsOk
  case span.marker
  of -1, 0x01, 0xD0 .. 0xD7, 0xD9:
    discard
  of 0xD8:
    result = jsBadMarker
  else:
    let remaining = data.len - pos
    if remaining < 2:
      result = jsTruncated
    else:
      let len = be16(data, pos)
      if len < 2:
        result = jsBadMarker
      elif len > remaining:
        result = jsTruncated
      else:
        span.a = pos + 2
        pos += len
        span.b = pos
        if reservedMarker(span.marker):
          result = jsBadMarker

type SegmentIdentifier = object
  marker: int
  kind: JpegSegmentKind
  text: string

const SegmentIdentifiers = [
  SegmentIdentifier(marker: 0xE0, kind: jkJfif, text: "JFIF\0"),
  SegmentIdentifier(marker: 0xE1, kind: jkExif, text: "Exif\0\0"),
  SegmentIdentifier(marker: 0xE1, kind: jkXmp, text: "http://ns.adobe.com/xap/1.0/\0"),
  SegmentIdentifier(
    marker: 0xE1, kind: jkXmpExtended, text: "http://ns.adobe.com/xmp/extension/\0"
  ),
  SegmentIdentifier(marker: 0xE2, kind: jkIcc, text: "ICC_PROFILE\0"),
  SegmentIdentifier(marker: 0xEE, kind: jkAdobe, text: "Adobe"),
]

func hasIdentifier(data: openArray[byte], span: SegmentSpan, text: string): bool =
  data.toOpenArray(0, span.b - 1).matches(span.a, text)

func segmentView*(data: openArray[byte], span: SegmentSpan): JpegSegment =
  ## Classifies a framed segment and locates the payload past its identifier.
  result = JpegSegment(
    marker: span.marker, whole: span.start ..< span.b, body: span.a ..< span.b
  )
  if span.marker == 0xFE:
    result.kind = jkComment
  else:
    for id in SegmentIdentifiers:
      if span.marker == id.marker and hasIdentifier(data, span, id.text):
        result.kind = id.kind
        result.body.a += id.text.len
        break

iterator jpegSegments*(data: openArray[byte]): JpegSegment {.raises: [].} =
  ## Yields complete segments after SOI through the first scan header (0xDA).
  ## The headers ended early if the iteration yields nothing or its last
  ## marker is different from 0xDA. EOI ends iteration. Fill and stray bytes
  ## between markers are skipped. TEM and restart markers have empty bodies.
  ##
  ## Use `data.toOpenArray(s.body.a, s.body.b)` for a view of the body.
  ## An empty body gives a zero-length view, including at the end of `data`.
  runnableExamples:
    let data = [0xFF'u8, 0xD8, 0xFF, 0xFE, 0, 3, 0x41]
    for s in jpegSegments(data):
      doAssert s.marker == 0xFE
      doAssert data.toOpenArray(s.body.a, s.body.b)[0] == 0x41

  if hasSoi(data):
    var pos = 2
    var span: SegmentSpan
    while true:
      let status = nextSegment(data, pos, span)
      if status != jsOk or span.marker < 0 or span.marker == 0xD9:
        break
      yield segmentView(data, span)
      if span.marker == 0xDA:
        break

func isJpegLs(data: openArray[byte], needsMore: var bool): bool =
  ## Whether the headers after SOI hold a JPEG-LS frame (SOF55) and no JPEG frame.
  # The decoder skips an FF F7 segment in a JPEG, so a JPEG frame decides against it.
  var
    pos = 2
    span: SegmentSpan
  result = false
  while true:
    let status = nextSegment(data, pos, span)
    case span.marker
    of 0xC0 .. 0xC3, 0xC5 .. 0xC7, 0xC9 .. 0xCB, 0xCD .. 0xCF:
      return false
    of -1:
      needsMore = true
      break
    of 0xD9, 0xDA:
      break
    else:
      if status != jsOk:
        needsMore = status == jsTruncated and not reservedMarker(span.marker)
        break
      result = result or span.marker == 0xF7

func matchesSignature(
    data: openArray[byte], pos: int, signature: string, needsMore: var bool
): bool =
  ## Records whether the bytes seen so far can still complete this signature.
  let count = min(max(0, data.len - pos), signature.len)
  for i in 0 ..< count:
    if data[pos + i] != byte(signature[i]):
      return false
  result = count == signature.len
  needsMore = needsMore or not result

func brandFormat(data: openArray[byte], pos: int, needsMore: var bool): JpegFormat =
  ## The format that the four-byte brand at `pos` stands for.
  const Brands = [
    ("heic", jfHeic),
    ("heix", jfHeic),
    ("hevc", jfHeic),
    ("hevx", jfHeic),
    ("heim", jfHeic),
    ("heis", jfHeic),
    ("avif", jfAvif),
    ("avis", jfAvif),
  ]
  result = jfUnknown
  for (brand, format) in Brands:
    if data.matchesSignature(pos, brand, needsMore):
      return format

func fileTypeFormat(data: openArray[byte], needsMore: var bool): JpegFormat =
  ## Names HEIC or AVIF from the brands of a file that starts with an `ftyp` box.
  result = brandFormat(data, 8, needsMore)
  if data.matchesSignature(8, "mif1", needsMore) or
      data.matchesSignature(8, "msf1", needsMore):
    # These main brands say nothing about the codec. Bytes 12 to 15 are the minor
    # version, and the compatible brands fill the rest of the box.
    let
      boxSize = int64(be16(data, 0)) shl 16 or be16(data, 2)
      finish = int(min(boxSize, 64))
    for pos in countup(16, finish - 4, 4):
      result = brandFormat(data, pos, needsMore)
      if result != jfUnknown:
        break

func skipWhitespace(data: openArray[byte], start: int): int =
  result = start
  for i in start ..< data.len:
    if char(data[i]) notin Whitespace:
      break
    inc result

const MarkupLimit = 20

func markupFormat(data: openArray[byte], needsMore: var bool): JpegFormat =
  var pos = skipWhitespace(data, 0)
  # The BOM and at least two markup bytes must fit the detection window.
  if pos + 5 <= MarkupLimit:
    if data.matchesSignature(pos, "\xEF\xBB\xBF", needsMore):
      pos = skipWhitespace(data, pos + 3)
  result = jfUnknown
  if pos + 2 <= MarkupLimit and data.matchesSignature(pos, "<", needsMore):
    if pos + 1 == data.len:
      needsMore = true
    elif char(data[pos + 1]) in Letters + {'!', '?'}:
      result = jfHtml

func prefixFormat*(data: openArray[byte], needsMore: var bool): JpegFormat =
  ## Identifies the format and reports whether a longer prefix could name it differently.
  const Signatures = [
    ("\x89PNG\r\n\x1A\n", jfPng),
    ("GIF87a", jfGif),
    ("GIF89a", jfGif),
    ("\xFF\x0A", jfJpegXl),
    ("\0\0\0\x0CJXL \r\n\x87\n", jfJpegXl),
    ("\xFF\x4F\xFF\x51", jfJpeg2000),
    ("\0\0\0\x0CjP  \r\n\x87\n", jfJpeg2000),
    ("II\x2A\0", jfTiff),
    ("MM\0\x2A", jfTiff),
    ("II\x2B\0", jfTiff),
    ("MM\0\x2B", jfTiff),
  ]
  needsMore = false
  if hasSoi(data):
    result = if isJpegLs(data, needsMore): jfJpegLs else: jfJpeg
  elif data.len == 0:
    result = jfEmpty
    needsMore = true
  else:
    var pending = false
    for (signature, format) in Signatures:
      if data.matchesSignature(0, signature, pending):
        return format
    if data.matches(0, "RIFF"):
      if data.matchesSignature(8, "WEBP", pending):
        return jfWebp
    if data.matchesSignature(4, "ftyp", pending):
      result = fileTypeFormat(data, pending)
    else:
      result =
        markupFormat(data.toOpenArray(0, min(data.len, MarkupLimit) - 1), pending)
    needsMore = result == jfUnknown and pending

func identifyFormat*(data: openArray[byte]): JpegFormat =
  ## Identifies the format from at most 64 bytes, or for a stream that starts with
  ## SOI from its headers up to the first frame or scan. `jfJpeg` also covers a JPEG
  ## that is refused later.
  var needsMore: bool
  result = prefixFormat(data, needsMore)
