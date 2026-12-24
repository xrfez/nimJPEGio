## Reading the length without checking the remaining bytes failed on a cut
## length. Accepting a length of 0 or 1 or a cut body changed the reader status.
## Reading past SOS or dropping the tables reader's marker refusal also changed statuses.

import std/assertions
import nimJPEGio

const
  Soi = @[0xFF'u8, 0xD8]
  Frame = @[0xFF'u8, 0xC0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0]
  Jfif = @[0xFF'u8, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
  Adobe = @[0xFF'u8, 0xEE, 0, 14, 0x41, 0x64, 0x6F, 0x62, 0x65, 0, 100, 0, 0, 0, 0, 0]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  DcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 0, 0]
  AcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 1, 63, 0]

proc checkReaders(
    data: openArray[byte],
    peekStatus, decodeStatus, tablesStatus: JpegStatus,
    label: string,
) =
  var
    tables, emptyTables: JpegTables
    dec: JpegDecoder
    dst: array[1, byte]
  doAssert peekJpeg(data).status == peekStatus, label & " peek"
  doAssert decodeJpeg(data, dst).status == decodeStatus, label & " decode"
  doAssert decodeJpeg(data, emptyTables, dst).status == decodeStatus,
    label & " with tables"
  doAssert decodeJpeg(dec, data, dst).status == decodeStatus, label & " with decoder"
  doAssert decodeJpeg(dec, data, emptyTables, dst).status == decodeStatus,
    label & " with decoder and tables"
  doAssert readJpegTables(data, tables) == tablesStatus, label & " read tables"

block framing:
  let prefix = Soi & @[0x17'u8, 0xFF, 0, 0xFF, 0xFF, 0x01, 0xFF, 0xD0, 0xFF, 0xD7]
  checkReaders(Soi & @[0xFF'u8, 0], jsNoFrame, jsNoFrame, jsOk, "stuffed zero")
  let data = prefix & @[0xFF'u8, 0xFE, 0, 2, 0xFF, 0xE1, 0, 4, 0xFF, 0xDA]
  for n in 0 .. data.len:
    let status =
      case n
      of 0, 1: jsNotJpeg
      of 14, 15, 18 .. 21: jsTruncated
      else: jsOk
    let imageStatus = if status == jsOk: jsNoFrame else: status
    checkReaders(
      data.toOpenArray(0, n - 1), imageStatus, imageStatus, status, "prefix " & $n
    )

  for length in [0'u8, 1]:
    let bad = prefix & @[0xFF'u8, 0xFE, 0, length] & Jfif
    checkReaders(bad, jsBadMarker, jsBadMarker, jsBadMarker, "length " & $length)
  checkReaders(
    prefix & @[0xFF'u8, 0xD9] & Scan, jsNoFrame, jsNoFrame, jsOk, "end marker"
  )
  checkReaders(prefix & Soi, jsBadMarker, jsBadMarker, jsBadMarker, "second SOI")
  checkReaders([0xFF'u8, 0xD9], jsNotJpeg, jsNotJpeg, jsNotJpeg, "wrong start code")
  checkReaders([0'u8, 0xD8], jsNotJpeg, jsNotJpeg, jsNotJpeg, "wrong start prefix")
  checkReaders(prefix & Scan, jsNoFrame, jsNoFrame, jsBadMarker, "scan before frame")
  for marker in [0x02'u8, 0xBF, 0xC8]:
    checkReaders(
      prefix & @[0xFF'u8, marker],
      jsTruncated,
      jsTruncated,
      jsBadMarker,
      "reserved marker without length " & $marker,
    )
    checkReaders(
      prefix & @[0xFF'u8, marker, 0, 2],
      jsBadMarker,
      jsBadMarker,
      jsBadMarker,
      "reserved marker with length " & $marker,
    )
  for marker in [0xC4'u8, 0xDB]:
    checkReaders(
      prefix & @[0xFF'u8, marker, 0, 3],
      jsTruncated,
      jsTruncated,
      jsTruncated,
      "cut table " & $marker,
    )
  for marker in [0xC0'u8, 0xDA]:
    checkReaders(
      prefix & @[0xFF'u8, marker],
      jsTruncated,
      jsTruncated,
      jsBadMarker,
      "tables refuse marker before reading length " & $marker,
    )

block afterFrame:
  let data = Soi & Frame & Jfif & Adobe & Scan
  for n in Soi.len + Frame.len .. data.len:
    let header = peekJpeg(data.toOpenArray(0, n - 1))
    doAssert header.ok and header.info.width == 1 and header.info.height == 1
    doAssert header.info.jfif == (n >= 33), "JFIF after frame at " & $n
    doAssert header.info.adobe == (n >= 49), "Adobe after frame at " & $n
  checkReaders(data, jsOk, jsMissingTable, jsBadMarker, "markers behind frame")
  checkReaders(data & Soi, jsOk, jsMissingTable, jsBadMarker, "stop at first scan")

block betweenScans:
  var tables = @[0xFF'u8, 0xDB, 0, 67, 0]
  for i in 0 ..< 64:
    tables.add 1
  for selector in [0'u8, 0x10]:
    tables.add @[
      0xFF'u8, 0xC4, 0, 20, selector, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    ]
  var frame = @Frame
  frame[1] = 0xC2
  let data =
    Soi & tables & frame & DcScan & @[0x7F'u8] & Jfif & Adobe & AcScan &
    @[0x7F'u8, 0xFF, 0xD9]
  var
    dec: JpegDecoder
    dst: array[1, byte]
  for n in Soi.len .. data.len:
    let header = peekJpeg(data.toOpenArray(0, n - 1))
    let decoded = decodeJpeg(dec, data.toOpenArray(0, n - 1), dst)
    doAssert not header.info.jfif and not header.info.adobe, "peek went past SOS"
    doAssert not decoded.info.jfif and not decoded.info.adobe, "metadata between scans"
  checkReaders(data, jsOk, jsOk, jsBadMarker, "complete two-scan image")
  doAssert dst == [128'u8], "one grey sample"
