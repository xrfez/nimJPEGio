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

proc addIccProfile*(segments: var seq[byte], profile: openArray[byte]): JpegStatus =
  ## Appends an ICC profile as consecutive APP2 segments. Chunks hold at most
  ## 65,519 profile bytes and are numbered from 1. Returns `jsBadMetadata` for
  ## an empty profile and `jsTooLarge` above 255 chunks. Leaves `segments`
  ## unchanged on failure. `profile` must not be a view of `segments`.
  if profile.len == 0:
    result = jsBadMetadata
  elif profile.len > MaxIccChunks * IccChunkSize:
    result = jsTooLarge
  else:
    let count = (profile.len - 1) div IccChunkSize + 1
    var pos = 0
    for number in 1 .. count:
      let size = min(IccChunkSize, profile.len - pos)
      segments.startSegment(0xE2, IccIdentifier, size + 2)
      segments.add [byte(number), byte(count)]
      segments.add profile.toOpenArray(pos, pos + size - 1)
      pos += size
    result = jsOk

proc addComment*(segments: var seq[byte], text: openArray[byte]): JpegStatus =
  ## Appends one COM segment. Returns `jsTooLarge` above 65,533 bytes and
  ## leaves `segments` unchanged. `text` must not be a view of `segments`.
  result = segments.addIdentified(0xFE, "", text)

proc validateSegments*(segments: openArray[byte]): JpegStatus =
  ## Checks encoder metadata before writing headers. Accepts an empty value or
  ## consecutive complete APPn and COM segments. Returns `jsBadMetadata` for
  ## bad framing, other markers, JFIF or Adobe segments.
  var pos = 0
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
    if segmentView(segments, span).kind in {jkJfif, jkAdobe}:
      result = jsBadMetadata
      break
