## Builds and checks JPEG metadata segments. Imports `segmentwalk` and `types`.

import ./[segmentwalk, types]

{.push raises: [].}

const
  MaxPayloadSize = 65_533
  IccIdentifier = "ICC_PROFILE\0"
  IccChunkSize = MaxPayloadSize - IccIdentifier.len - 2
  MaxIccChunks = 255

func metadataMarker(marker: int): bool =
  marker in 0xE0 .. 0xEF or marker == 0xFE

proc startSegment(
    segments: var seq[byte], marker: int, identifier: string, bodySize: int
) =
  let length = 2 + identifier.len + bodySize
  segments.add [0xFF'u8, byte(marker), byte(length shr 8), byte(length and 0xFF)]
  for c in identifier:
    segments.add byte(c)

proc addIdentified(
    segments: var seq[byte],
    marker: int,
    identifier: string,
    payload: openArray[byte],
    maxBodySize = MaxPayloadSize,
): JpegStatus =
  if payload.len > min(maxBodySize, MaxPayloadSize - identifier.len):
    result = jsTooLarge
  else:
    segments.startSegment(marker, identifier, payload.len)
    segments.add payload
    result = jsOk

proc addSegment*(
    segments: var seq[byte], marker: int, payload: openArray[byte]
): JpegStatus =
  ## Appends one APPn (0xE0..0xEF) or COM (0xFE) segment. Returns `jsBadMarker`
  ## for other markers and `jsTooLarge` for payloads over 65,533 bytes. Leaves
  ## `segments` unchanged on failure. `payload` must not be a view of `segments`.
  if not metadataMarker(marker):
    result = jsBadMarker
  else:
    result = segments.addIdentified(marker, "", payload)

proc addExif*(segments: var seq[byte], tiff: openArray[byte]): JpegStatus =
  ## Appends an APP1 segment with the Exif identifier followed by `tiff`.
  ## Returns `jsTooLarge` above 65,527 bytes and leaves `segments` unchanged.
  ## `tiff` must not be a view of `segments`.
  result = segments.addIdentified(0xE1, "Exif\0\0", tiff)

proc addXmp*(segments: var seq[byte], packet: openArray[byte]): JpegStatus =
  ## Appends an APP1 segment with the XMP identifier followed by `packet`.
  ## Returns `jsTooLarge` above 65,502 bytes and leaves `segments` unchanged.
  ## `packet` must not be a view of `segments`.
  result =
    segments.addIdentified(0xE1, "http://ns.adobe.com/xap/1.0/\0", packet, 65_502)

proc addIccProfileWithin*(
    segments: var seq[byte], profile: openArray[byte], maxBytes: int
): JpegStatus =
  ## A profile that needs more than `maxBytes` of APP2 segments is omitted with `jsOk`.
  if profile.len == 0:
    result = jsBadMetadata
  elif profile.len > MaxIccChunks * IccChunkSize:
    result = jsTooLarge
  else:
    let count = (profile.len - 1) div IccChunkSize + 1
    let segmentBytes = profile.len + count * (4 + IccIdentifier.len + 2)
    if segmentBytes <= maxBytes:
      var pos = 0
      for number in 1 .. count:
        let size = min(IccChunkSize, profile.len - pos)
        segments.startSegment(0xE2, IccIdentifier, size + 2)
        segments.add [byte(number), byte(count)]
        segments.add profile.toOpenArray(pos, pos + size - 1)
        pos += size
    result = jsOk

proc addIccProfile*(segments: var seq[byte], profile: openArray[byte]): JpegStatus =
  ## Appends an ICC profile as consecutive APP2 segments. Chunks hold at most
  ## 65,519 profile bytes and are numbered from 1. Returns `jsBadMetadata` for
  ## an empty profile and `jsTooLarge` above 255 chunks. Leaves `segments`
  ## unchanged on failure. `profile` must not be a view of `segments`.
  result = addIccProfileWithin(segments, profile, high(int))

proc addComment*(segments: var seq[byte], text: openArray[byte]): JpegStatus =
  ## Appends one COM segment. Returns `jsTooLarge` above 65,533 bytes and
  ## leaves `segments` unchanged. `text` must not be a view of `segments`.
  result = segments.addIdentified(0xFE, "", text)

proc validateSegments*(segments: openArray[byte], hasIcc: var bool): JpegStatus =
  ## Checks encoder metadata before writing headers. Accepts an empty value or
  ## consecutive complete APPn and COM segments. Returns `jsBadMetadata` for
  ## bad framing, other markers, JFIF or Adobe segments. On success, `hasIcc`
  ## reports whether the list contains an ICC segment.
  var pos = 0
  hasIcc = false
  result = jsOk
  while pos < segments.len:
    let start = pos
    var span: SegmentSpan
    if nextSegment(segments, pos, span) != jsOk:
      result = jsBadMetadata
      break
    if span.start != start or not metadataMarker(span.marker):
      result = jsBadMetadata
      break
    let kind = segmentView(segments, span).kind
    if kind in {jkJfif, jkAdobe}:
      result = jsBadMetadata
      break
    hasIcc = hasIcc or kind == jkIcc

proc validateSegments*(segments: openArray[byte]): JpegStatus =
  ## Checks encoder metadata using the same framing and marker rules.
  var hasIcc: bool
  result = validateSegments(segments, hasIcc)

func tiffShift(i, size: int, little: bool): int =
  if little:
    8 * i
  else:
    8 * (size - 1 - i)

func tiffWord(data: openArray[byte], offset: int64, size: int, little: bool): uint32 =
  # The caller bounds the entire field against the end of its Exif segment.
  for i in 0 ..< size:
    result = result or (uint32(data[int(offset) + i]) shl tiffShift(i, size, little))

proc patchOrientation(
    segments: var seq[byte], start, finish: int64, orientation: int
): JpegStatus =
  # TIFF byte order followed by the magic SHORT (42), viewed as a little-endian word.
  const
    LittleHeader = 0x002A4949'u32
    BigHeader = 0x2A004D4D'u32
    TiffShort = 3'u32
    TiffLong = 4'u32
  result = if orientation == 1: jsOk else: jsBadMetadata
  let length = finish - start
  if length >= 8:
    let header = tiffWord(segments, start, 4, true)
    if header in [LittleHeader, BigHeader]:
      let
        little = header == LittleHeader
        offset = int64(tiffWord(segments, start + 4, 4, little))
      if offset in 8'i64 .. length - 2:
        let
          first = offset + 2
          available = (length - first) div 12
          count = int64(tiffWord(segments, start + offset, 2, little))
        # Like readExif, scan only complete IFD0 entries and stop at the first tag.
        for i in 0'i64 ..< min(count, available):
          let entry = start + first + i * 12
          if tiffWord(segments, entry, 2, little) == 0x0112:
            let kind = tiffWord(segments, entry + 2, 2, little)
            if kind in [TiffShort, TiffLong] and
                tiffWord(segments, entry + 4, 4, little) == 1:
              let size = if kind == TiffShort: 2 else: 4
              for j in 0 ..< size:
                segments[int(entry + 8) + j] =
                  byte(uint32(orientation) shr tiffShift(j, size, little))
              result = jsOk
            break

proc appendOrientation(segments: var seq[byte], orientation: int): JpegStatus =
  #!fmt: off
  let tiff = [
    0x49'u8, 0x49, 42, 0, 8, 0, 0, 0, # Little-endian TIFF header, IFD0 at 8.
    1, 0, # One IFD0 entry.
    0x12, 0x01, # Tag: orientation.
    3, 0, # Type: SHORT.
    1, 0, 0, 0, # Count.
    byte(orientation), 0, 0, 0, # Inline value, padded to four bytes.
    0, 0, 0, 0, # No next directory.
  ]
  #!fmt: on
  result = segments.addExif(tiff)

proc setOrientation*(segments: var seq[byte], orientation: int): JpegStatus =
  ## Sets EXIF orientation (1..8) in copied JPEG metadata. Patches the first
  ## orientation tag in IFD0 of the first Exif segment when the entry is complete
  ## and holds a single SHORT or LONG. The first tag counts even when unreadable
  ## or duplicated. Setting 1 succeeds without a write if that tag is missing
  ## or unreadable.
  ## Without an Exif segment, setting 2..8 appends a minimal Exif segment.
  ## Returns `jsBadMetadata` for invalid segments, an out-of-range value, or
  ## setting 2..8 in an existing Exif segment without a writable orientation
  ## entry. Any failure preserves `segments`.
  ##
  ## After turning the pixels upright, set 1 for viewers that use EXIF.
  ## EXIF's densities, pixel size and thumbnail still describe the unturned
  ## picture. An XMP `tiff:Orientation` keeps its original value. A viewer that
  ## uses it may turn the picture again.
  if orientation notin 1 .. 8 or segments.validateSegments() != jsOk:
    result = jsBadMetadata
  else:
    result = jsOk
    var pos = 0
    while pos < segments.len:
      var span: SegmentSpan
      discard nextSegment(segments, pos, span) # Framing has already been validated.
      let segment = segmentView(segments, span)
      if segment.kind == jkExif:
        return
          patchOrientation(segments, int64(segment.body.a), int64(span.b), orientation)
    if orientation != 1:
      result = appendOrientation(segments, orientation)
