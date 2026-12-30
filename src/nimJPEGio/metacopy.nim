## Changes JPEG metadata while copying the coded picture.

import ./[atomicfile, exif, files, metadata, segmentbuild, segmentwalk, tables, types]

{.push raises: [].}

const
  JfifSize = 14
  AdobeSize = 12

func readFrame(
    data: openArray[byte], span: SegmentSpan, components: var int
): JpegStatus =
  let a = span.a
  if components != 0 or span.b - a < 6:
    result = jsBadFrame
  else:
    let count = int(data[a + 5])
    if data[a] != 8:
      result = jsPrecision
    elif be16(data, a + 1) == 0:
      result = jsDnl
    elif be16(data, a + 3) == 0:
      result = jsBadFrame
    elif count notin 1 .. 4:
      result = jsComponents
    elif span.b - a != 6 + 3 * count:
      result = jsBadFrame
    else:
      components = count
      result = jsOk

func readScan(data: openArray[byte], span: SegmentSpan, components: int): JpegStatus =
  if components == 0:
    result = jsNoFrame
  elif span.b == span.a:
    result = jsBadScan
  else:
    let count = int(data[span.a])
    result =
      if count notin 1 .. components or span.b - span.a != 4 + 2 * count:
        jsBadScan
      else:
        jsOk

func checkMarker(
    data: openArray[byte], span: SegmentSpan, components: var int, inScan, sawScan: bool
): JpegStatus =
  result =
    case span.marker
    of -1:
      (if sawScan: jsOk else: jsTruncated)
    of 0xD9:
      if components == 0:
        jsNoFrame
      elif not sawScan:
        jsNoScan
      else:
        jsOk
    of 0xC0 .. 0xC2:
      readFrame(data, span, components)
    of 0xDA:
      readScan(data, span, components)
    of 0xD0 .. 0xD7:
      (if inScan: jsOk else: jsBadMarker)
    of 0xDD:
      (if span.b - span.a == 2: jsOk else: jsBadMarker)
    of 0xC9, 0xCA, 0xCC:
      jsArithmetic
    of 0xC3, 0xCB:
      jsLossless
    of 0xC5 .. 0xC7, 0xCD .. 0xCF, 0xDE, 0xDF:
      jsHierarchical
    of 0xDC:
      jsDnl
    of 0x01, 0xF0 .. 0xFD:
      jsBadMarker
    else:
      jsOk

func checkGap(
    data: openArray[byte], start, finish: int, inScan, atEof: bool
): JpegStatus =
  if not inScan:
    for i in start ..< finish:
      if data[i] != 0xFF:
        return jsBadMarker
  result =
    if atEof and finish > start and data[finish - 1] == 0xFF: jsTruncated else: jsOk

type CopyPlan = object
  finish: int # Replay the input up to this offset, excluding deleted final segments.
  kept: int # Output size before inserting replacement segments.

func scanEnd(data: openArray[byte], start, finish: int): int =
  # Fill before a deleted marker needs a later marker to belong to.
  result = finish
  while result > start and data[result - 1] == 0xFF:
    dec result

proc walk(
    data, segments: openArray[byte],
    output: var seq[byte],
    plan: var CopyPlan,
    copying: static bool,
): JpegStatus =
  # Measure and validate before replaying into the isolated output buffer.
  var
    pos = 2
    span: SegmentSpan
    components, removed: int
    inScan, sawScan, inserted: bool
  when copying:
    var copyFrom = 0
  while true:
    let start = pos
    let framing = nextSegment(data, pos, span)
    let atEof = span.marker == -1
    result = checkGap(data, start, (if atEof: pos else: span.start), inScan, atEof)
    if result != jsOk:
      break
    if framing != jsOk:
      result = framing
      break
    result = checkMarker(data, span, components, inScan, sawScan)
    if result != jsOk:
      break
    if span.marker in {0xE0 .. 0xEF, 0xFE}:
      let
        kind = segmentView(data, span).kind
        size =
          case kind
          of jkJfif: JfifSize
          of jkAdobe: AdobeSize
          else: 0
      if span.b - span.a < size:
        result = jsBadMetadata
        break
      when copying:
        output.add data.toOpenArray(copyFrom, span.start - 1)
        case kind
        of jkJfif:
          output.add [0xFF'u8, 0xE0, 0, byte(JfifSize + 2)]
          output.add data.toOpenArray(span.a, span.a + JfifSize - 3)
          output.add [0'u8, 0] # No thumbnail dimensions or pixels.
        of jkAdobe:
          output.add [0xFF'u8, 0xEE, 0, byte(AdobeSize + 2)]
          output.add data.toOpenArray(span.a, span.a + AdobeSize - 1)
        else:
          discard
        copyFrom = pos
      else:
        if size == 0:
          if inScan:
            let finish = scanEnd(data, start, span.start)
            plan = CopyPlan(finish: finish, kept: finish - removed)
          removed += pos - span.start
        else:
          removed += pos - span.start - (size + 4)
          plan = CopyPlan(finish: pos, kept: pos - removed)
    else:
      when copying:
        if not inserted:
          output.add data.toOpenArray(copyFrom, start - 1)
          output.add segments
          copyFrom = start
          inserted = true
      else:
        if not atEof or inScan:
          plan = CopyPlan(finish: pos, kept: pos - removed)
    if atEof or span.marker == 0xD9:
      when copying:
        output.add data.toOpenArray(copyFrom, pos - 1)
      break
    inScan = span.marker in {0xDA, 0xD0 .. 0xD7}
    sawScan = sawScan or span.marker == 0xDA

proc replace(
    data: openArray[byte], dst: var seq[byte], segments: openArray[byte], maxBytes: int
): JpegStatus =
  result =
    if segments.len > maxBytes:
      jsTooLarge
    else:
      validateSegments(segments)
  if result == jsOk:
    if identifyFormat(data) != jfJpeg:
      result = jsNotJpeg
    else:
      var
        output: seq[byte] = @[]
        plan: CopyPlan
      result = walk(data, segments, output, plan, false)
      if result == jsOk:
        if plan.kept > min(maxBytes, high(int) - dst.len) - segments.len:
          result = jsTooLarge
        else:
          let plannedSize = plan.kept + segments.len
          output = newSeqOfCap[byte](plannedSize)
          discard
            walk(data.toOpenArray(0, plan.finish - 1), segments, output, plan, true)
          assert output.len == plannedSize,
            "metadata copy differs from its planned size"
          if dst.len == 0:
            dst = output
          else:
            dst.add output

proc strip(data: openArray[byte], dst: var seq[byte], maxBytes: int): JpegStatus =
  var
    info: JpegInfo
    segments, profile: seq[byte] = @[]
  for segment in jpegSegments(data):
    if segment.kind == jkExif:
      readExif(info, data.toOpenArray(segment.body.a, segment.body.b))
      break
  discard setOrientation(segments, max(1, info.orientation))
  # Absent or damaged chunk sets leave `profile` empty, which appends no ICC.
  discard readIccProfile(data, profile)
  discard addIccProfile(segments, profile)
  result = replace(data, dst, segments, maxBytes)

proc editFile(
    srcPath, dstPath: string,
    segments: openArray[byte],
    maxBytes: int,
    stripping: static bool,
): JpegStatus {.raises: [IOError].} =
  var data, output: seq[byte] = @[]
  if '\0' in srcPath:
    raise newException(IOError, "invalid JPEG source path " & srcPath)
  try:
    result = readJpegBytes(srcPath, maxBytes, data)
  except IOError as e:
    raise newException(IOError, "cannot read JPEG file " & srcPath & " (" & e.msg & ")")
  if result == jsOk:
    when stripping:
      result = strip(data, output, maxBytes)
    else:
      result = replace(data, output, segments, maxBytes)
    if result == jsOk:
      writeOrReplace(dstPath, output)

proc stripMetadata*(
    srcPath, dstPath: string, maxBytes = 1 shl 28
): JpegStatus {.raises: [IOError].} =
  ## Strips a JPEG file using the same preservation rules as the byte overload.
  ## The input and output each have a `maxBytes` limit. A negative limit
  ## or excess size returns `jsTooLarge`. File errors raise `IOError`
  ## and name the path. The source and destination can be the same file.
  ## Uses the same destination rules as `writeJpeg`. An atomic rename installs
  ## an ordinary file, keeps existing permission bits and follows symbolic links.
  ## A new file gets the permissions `writeFile` would give it.
  ## A failed replacement leaves the old file intact or the path absent.
  ## A destination the process may not write to raises `IOError`. Devices, pipes
  ## and paths naming open descriptors receive the bytes directly. A failed direct
  ## write can leave a partial JPEG.
  result = editFile(srcPath, dstPath, [], maxBytes, true)

proc replaceMetadata*(
    srcPath, dstPath: string, segments: openArray[byte], maxBytes = 1 shl 28
): JpegStatus {.raises: [IOError].} =
  ## Replaces a JPEG file's metadata using the same segment rules as the
  ## byte overload. Shares the byte limit, destination rules and error
  ## behavior of the file overload of `stripMetadata`.
  result = editFile(srcPath, dstPath, segments, maxBytes, false)

proc replaceMetadata*(
    data: openArray[byte], dst: var seq[byte], segments: openArray[byte]
): JpegStatus {.raises: [].} =
  ## Appends a JPEG with replaced metadata to `dst`; `data` and `segments` are
  ## only read. Keeps JFIF and Adobe headers in place, trimming their tails and
  ## clearing JFIF thumbnail dimensions.
  ## Replaces all other APP and COM segments, even between scans. Inserts the
  ## supplied complete APP and COM segments after the leading metadata, before
  ## coding markers. `segments` may be empty and may not contain JFIF or Adobe.
  ## Supply at most one ICC profile. Omit `jkIcc` from `copySegments` before
  ## calling `addIccProfile`. Duplicate chunks can pass framing checks but make
  ## `readIccProfile` return `jsBadMetadata`. Update or omit XMP if its orientation
  ## disagrees with EXIF. `setOrientation` changes only EXIF.
  ##
  ## Discards everything after the first end-of-image marker (EOI). A stream
  ## ending cleanly in a scan can omit EOI. Unmarked bytes stay in the copy
  ## while the stream is still in a scan. To ensure the trailer is gone,
  ## reject images without EOI or decode the pixels and write a new JPEG.
  ##
  ## Checks framing only. Tables, selectors, scan scripts and entropy may still
  ## fail to decode. A missing SOI or a JPEG-LS stream returns `jsNotJpeg`.
  ## Returns `jsBadMetadata` for invalid replacement segments
  ## or short identified JFIF or Adobe headers, and `jsTooLarge` if the appended
  ## result cannot fit in `dst`. Either input may be a view of `dst`. A failure
  ## leaves `dst` unchanged.
  result = replace(data, dst, segments, high(int))

proc stripMetadata*(
    data: openArray[byte], dst: var seq[byte]
): JpegStatus {.raises: [].} =
  ## Appends a JPEG with only JFIF and Adobe headers, a complete ICC profile and
  ## a minimal EXIF segment for orientations 2 through 8. Orientation and ICC
  ## come from before the first scan. Drops damaged ICC chunk sets and all other
  ## metadata, including JFIF thumbnails. Discards bytes after the first
  ## end-of-image marker (EOI). Without EOI, unmarked bytes stay while the
  ## stream is still in a scan. To ensure the trailer is gone, reject images
  ## without EOI or decode the pixels and write a new JPEG.
  ## Shares the framing and destination rules of `replaceMetadata`.
  result = strip(data, dst, high(int))
