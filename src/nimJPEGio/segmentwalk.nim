## Reads JPEG marker framing. Imports `tables` and `types`.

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
        if span.marker in {0x02 .. 0xBF, 0xC8}:
          result = jsBadMarker
