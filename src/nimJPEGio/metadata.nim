## Collects metadata spread over header segments. Imports `segmentwalk` and `types`.

import ./[segmentwalk, types]

{.push raises: [].}

type IccChunks = object
  count: int ## Chunks the profile is split into; 0 until one is seen.
  found: int ## Chunks seen so far, each with its own number.
  total: int ## Profile bytes in them.
  data: array[1 .. 255, Slice[int]] ## Where the bytes lie, by chunk number.
  seen: array[1 .. 255, bool]

func add(chunks: var IccChunks, data: openArray[byte], body: Slice[int]): bool =
  ## Records one chunk: its number, the chunk count, then profile bytes. False
  ## when the chunk is cut, repeated or disagrees with the ones before it.
  result = false
  if body.len >= 2:
    let
      number = int(data[body.a])
      count = int(data[body.a + 1])
    if number >= 1 and number <= count and (chunks.count == 0 or count == chunks.count):
      if not chunks.seen[number]:
        chunks.count = count
        chunks.seen[number] = true
        chunks.data[number] = body.a + 2 .. body.b
        chunks.total += body.len - 2
        inc chunks.found
        result = true

func earlyEnd(data: openArray[byte], pos: int): JpegStatus =
  ## Why the headers stop at `pos` without a scan header. `jsOk` for an
  ## end-of-image marker: such headers are whole.
  var
    next = pos
    span: SegmentSpan
  result = nextSegment(data, next, span)
  if result == jsOk and span.marker < 0:
    result = jsTruncated

proc readIccProfile*(
    data: openArray[byte], dst: var seq[byte], maxBytes = 1 shl 24
): JpegStatus =
  ## Appends the ICC profile of a JPEG stream to `dst`, its chunks joined in the
  ## order of their numbers. Only the headers up to the first scan header are read,
  ## and the profile's content is not checked. On any status but `jsOk`, `dst` is
  ## unchanged. `data` must not be a view of `dst`.
  ##
  ## Header validation precedes the size check. A malformed or repeated chunk
  ## takes precedence over later framing errors, even after a complete set.
  ## An end-of-image marker closes the headers, like a first scan header.
  ## Framing errors matter only while chunks are incomplete or absent.
  ##
  ## - `jsNotJpeg`: no start-of-image marker.
  ## - `jsAbsent`: the headers hold no profile.
  ## - `jsBadMetadata`: a chunk is missing, repeated, too short for its number and
  ##   count, numbered 0 or above the count, or disagrees about the count; or all
  ##   chunks are there and hold no bytes.
  ## - `jsTruncated`, `jsBadMarker`: the headers are cut or damaged before the
  ##   profile is complete or while it is absent.
  ## - `jsTooLarge`: the profile is longer than `maxBytes`. The default holds any
  ##   profile a JPEG stream can carry.
  if not hasSoi(data):
    result = jsNotJpeg
  else:
    var
      chunks: IccChunks
      pos = 2
      scanSeen = false
    result = jsOk
    for s in jpegSegments(data):
      pos = s.whole.b + 1
      scanSeen = s.marker == 0xDA
      if s.kind == jkIcc:
        if not chunks.add(data, s.body):
          result = jsBadMetadata
          break
    if result == jsOk:
      let complete = chunks.count > 0 and chunks.found == chunks.count
      if not complete and not scanSeen:
        result = earlyEnd(data, pos)
      if result == jsOk:
        if chunks.count == 0:
          result = jsAbsent
        elif not complete or chunks.total == 0:
          result = jsBadMetadata
        elif chunks.total > maxBytes:
          result = jsTooLarge
        else:
          for i in 1 .. chunks.count:
            dst.add data.toOpenArray(chunks.data[i].a, chunks.data[i].b)
