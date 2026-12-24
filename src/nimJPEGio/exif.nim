## Reads orientation and density from EXIF IFD0. Imports `types`.

import ./types

{.push raises: [].}

type
  ByteOrder = enum
    littleEndianTiff
    bigEndianTiff
    unknownOrder

  ExifTag = enum
    etOther
    etOrientation
    etXResolution
    etYResolution
    etUnit

const
  TiffShort = 3'u32
  TiffLong = 4'u32
  TiffRational = 5'u32

func read16(data: openArray[byte], offset: int64, order: ByteOrder): uint32 =
  let i = int(offset)
  if order == littleEndianTiff:
    result = uint32(data[i]) or (uint32(data[i + 1]) shl 8)
  else:
    result = (uint32(data[i]) shl 8) or uint32(data[i + 1])

func read32(data: openArray[byte], offset: int64, order: ByteOrder): uint32 =
  let
    first = read16(data, offset, order)
    second = read16(data, offset + 2, order)
  if order == littleEndianTiff:
    result = first or (second shl 16)
  else:
    result = (first shl 16) or second

func resolution(
    data: openArray[byte], offset: int64, order: ByteOrder, state: var JpegExifState
): float64 =
  if offset <= int64(data.len) - 8:
    let denominator = read32(data, offset + 4, order)
    if denominator != 0:
      result = float64(read32(data, offset, order)) / float64(denominator)
    else:
      state = jeDamaged
  else:
    state = jeDamaged

func entryTag(number: uint32): ExifTag =
  case number
  of 0x0112: etOrientation
  of 0x011A: etXResolution
  of 0x011B: etYResolution
  of 0x0128: etUnit
  else: etOther

func validType(tag: ExifTag, kind: uint32): bool =
  case tag
  of etOrientation:
    kind == TiffShort or kind == TiffLong
  of etUnit:
    kind == TiffShort
  of etXResolution, etYResolution:
    kind == TiffRational
  of etOther:
    false

func readEntry(
    info: var JpegInfo,
    data: openArray[byte],
    entry: int64,
    tag: ExifTag,
    order: ByteOrder,
) =
  let kind = read16(data, entry + 2, order)
  if read32(data, entry + 4, order) != 1 or not validType(tag, kind):
    info.exif = jeDamaged
  else:
    let valueOffset = entry + 8
    case tag
    of etOrientation:
      let value =
        if kind == TiffShort:
          read16(data, valueOffset, order)
        else:
          read32(data, valueOffset, order)
      if value in 1'u32 .. 8'u32:
        info.orientation = int(value)
      else:
        info.exif = jeDamaged
    of etUnit:
      info.exifDensity.unit =
        case read16(data, valueOffset, order)
        of 1: juNone
        of 2: juInch
        of 3: juCm
        else: juUnknown
    of etXResolution, etYResolution:
      let offset = int64(read32(data, valueOffset, order))
      let value = resolution(data, offset, order, info.exif)
      case tag
      of etXResolution:
        info.exifDensity.x = value
      else:
        info.exifDensity.y = value
    of etOther:
      discard

func readDirectory(
    info: var JpegInfo, data: openArray[byte], offset: int64, order: ByteOrder
) =
  let
    first = offset + 2
    available = (int64(data.len) - first) div 12
  var
    count = int64(read16(data, offset, order))
    seen: set[ExifTag]
  # A truncated directory can still supply facts from its complete entries.
  info.exif = jeRead
  if count > available:
    info.exif = jeDamaged
    count = available
  for i in 0'i64 ..< count:
    let entry = first + i * 12
    let tag = entryTag(read16(data, entry, order))
    if tag != etOther:
      if tag in seen:
        info.exif = jeDamaged
      else:
        seen.incl tag
        readEntry(info, data, entry, tag, order)
  if etUnit notin seen:
    info.exifDensity.unit = juInch

func readExif*(info: var JpegInfo, data: openArray[byte]) =
  ## Reads the TIFF payload after the EXIF identifier into a fresh set of EXIF
  ## fields. Reads only IFD0 and retains facts from complete, valid entries.
  info.exif = jeDamaged
  if data.len >= 8:
    let order =
      case read16(data, 0, bigEndianTiff)
      of 0x4949: littleEndianTiff
      of 0x4D4D: bigEndianTiff
      else: unknownOrder
    if order != unknownOrder and read16(data, 2, order) == 42:
      let offset = int64(read32(data, 4, order))
      if offset >= 8 and offset <= int64(data.len) - 2:
        readDirectory(info, data, offset, order)
