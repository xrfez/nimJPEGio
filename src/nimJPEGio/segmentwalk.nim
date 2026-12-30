## Reads JPEG marker framing. Imports `tables` and `types`.

from std/strutils import Whitespace
import ./[tables, types]

{.push raises: [].}

type SegmentSpan* = object
  marker*: int ## -1 when the search reaches the end of the data.
  start*: int ## The final 0xFF before the marker code.
  a*, b*: int ## Payload bounds, with an exclusive end.

func hasSoi*(data: openArray[byte]): bool =
  ## Returns whether the stream starts with a start-of-image marker.
  if data.len >= 2:
    result = data[0] == 0xFF and data[1] == 0xD8

func matches(data: openArray[byte], start: int, signature: string): bool =
  if start + signature.len <= data.len:
    for i, c in signature:
      if data[start + i] != byte(c):
        return false
    result = true

func fileTypeFormat(data: openArray[byte]): JpegFormat =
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
  for (brand, format) in Brands:
    if data.matches(8, brand):
      return format
  if data.matches(8, "mif1") or data.matches(8, "msf1"):
    # Bytes 12..15 are the minor version. The first compatible brand is at 16.
    result =
      if data.matches(16, "avif") or data.matches(16, "avis"): jfAvif else: jfHeic

func skipWhitespace(data: openArray[byte], start: int): int =
  result = start
  for i in start ..< data.len:
    if char(data[i]) notin Whitespace:
      break
    inc result

func markupFormat(data: openArray[byte]): JpegFormat =
  var pos = skipWhitespace(data, 0)
  if data.matches(pos, "\xEF\xBB\xBF"):
    pos = skipWhitespace(data, pos + 3)
  if data.matches(pos, "<"):
    result = jfHtml

func identifyFormat*(data: openArray[byte]): JpegFormat =
  ## Identifies the format from at most 20 bytes. JPEG-LS needs a marker walk.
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
  if hasSoi(data):
    result = jfJpeg
  elif data.len == 0:
    result = jfEmpty
  else:
    for (signature, format) in Signatures:
      if data.matches(0, signature):
        return format
    if data.matches(0, "RIFF") and data.matches(8, "WEBP"):
      result = jfWebp
    elif data.matches(4, "ftyp"):
      result = fileTypeFormat(data)
    else:
      result = markupFormat(data.toOpenArray(0, min(data.len, 20) - 1))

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
        if span.marker == 0xF7: # SOF55 identifies JPEG-LS.
          result = jsNotJpeg
        elif span.marker in {0x02 .. 0xBF, 0xC8}:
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
  result = false
  if text.len <= span.b - span.a:
    for i, c in text:
      if data[span.a + i] != byte(c):
        return false
    result = true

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
  ## A JPEG-LS frame header ends iteration.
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
