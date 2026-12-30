## Reading the length without checking the remaining bytes failed on a cut
## length. Accepting a length of 0 or 1 or a cut body changed the reader status.
## Reading past SOS or dropping the tables reader's marker refusal also changed statuses.

## Skipping the identifier checks changed the kinds and body offsets. Reading
## beyond the first scan or skipping a segment broke the prefix or fixture checks.
## Matching an identifier past the end of its segment took a stray byte for part of it.

import std/[assertions, os]
import nimJPEGio

const
  Soi = @[0xFF'u8, 0xD8]
  Frame = @[0xFF'u8, 0xC0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0]
  Jfif = @[0xFF'u8, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
  Adobe = @[0xFF'u8, 0xEE, 0, 14, 0x41, 0x64, 0x6F, 0x62, 0x65, 0, 100, 0, 0, 0, 0, 0]
  Scan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0]
  DcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 0, 0, 0]
  AcScan = @[0xFF'u8, 0xDA, 0, 8, 1, 1, 0, 1, 63, 0]
  Stored = JpegOptions(output: joStored)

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
  doAssert decodeJpeg(data, dst, Stored).status == decodeStatus, label & " decode"
  doAssert decodeJpeg(data, emptyTables, dst, Stored).status == decodeStatus,
    label & " with tables"
  doAssert decodeJpeg(dec, data, dst, Stored).status == decodeStatus,
    label & " with decoder"
  doAssert decodeJpeg(dec, data, emptyTables, dst, Stored).status == decodeStatus,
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
  checkReaders(
    Soi & Frame & @[0xFF'u8, 0xDD, 0, 2] & Scan,
    jsOk,
    jsBadMarker,
    jsBadMarker,
    "stop at bad DRI",
  )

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
    let decoded = decodeJpeg(dec, data.toOpenArray(0, n - 1), dst, Stored)
    doAssert not header.info.jfif and not header.info.adobe, "peek went past SOS"
    doAssert not decoded.info.jfif and not decoded.info.adobe, "metadata between scans"
  checkReaders(data, jsOk, jsOk, jsBadMarker, "complete two-scan image")
  doAssert dst == [128'u8], "one grey sample"

proc checkPrefixes(data: openArray[byte], expected: openArray[JpegSegment]) =
  for n in 0 .. data.len:
    var count = 0
    for s in jpegSegments(data.toOpenArray(0, n - 1)):
      doAssert count < expected.len, "unexpected segment at prefix " & $n
      doAssert s == expected[count], "segment " & $count & " at prefix " & $n
      doAssert data.toOpenArray(0, n - 1).toOpenArray(s.body.a, s.body.b).len ==
        s.body.b + 1 - s.body.a, "body view at prefix " & $n
      inc count
    var complete = 0
    for s in expected:
      if s.whole.b < n:
        inc complete
    doAssert count == complete, "missing segment at prefix " & $n

proc bytesOf(text: string): seq[byte] =
  result = newSeq[byte](text.len)
  for i, c in text:
    result[i] = byte(c)

block identifierInsideSegment:
  let data = Soi & @[0xFF'u8, 0xEE, 0, 6] & bytesOf("Adob") & bytesOf("e") & Scan
  var kinds: seq[JpegSegmentKind] = @[]
  for s in jpegSegments(data):
    kinds.add s.kind
  doAssert kinds == @[jkOther, jkOther], "identifier read past its segment"

block kindsAndSlices:
  let data =
    Soi & Frame & Jfif & Adobe &
    @[0xFF'u8, 0xE1, 0, 9, 0x45, 0x78, 0x69, 0x66, 0, 0, 0xA9] & @[0xFF'u8, 0xE1, 0, 32] &
    bytesOf("http://ns.adobe.com/xap/1.0/\0\xAB") & @[0xFF'u8, 0xE1, 0, 37] &
    bytesOf("http://ns.adobe.com/xmp/extension/\0") & @[0xFF'u8, 0xE2, 0, 17] &
    bytesOf("ICC_PROFILE\0\1\2\xAC") & @[0xFF'u8, 0xFE, 0, 3, 0xFF] & Scan & @[0x3F'u8] &
    Adobe & Scan
  checkPrefixes(
    data,
    [
      JpegSegment(marker: 0xC0, kind: jkOther, whole: 2 .. 14, body: 6 .. 14),
      JpegSegment(marker: 0xE0, kind: jkJfif, whole: 15 .. 32, body: 24 .. 32),
      JpegSegment(marker: 0xEE, kind: jkAdobe, whole: 33 .. 48, body: 42 .. 48),
      JpegSegment(marker: 0xE1, kind: jkExif, whole: 49 .. 59, body: 59 .. 59),
      JpegSegment(marker: 0xE1, kind: jkXmp, whole: 60 .. 93, body: 93 .. 93),
      JpegSegment(marker: 0xE1, kind: jkXmpExtended, whole: 94 .. 132, body: 133 .. 132),
      JpegSegment(marker: 0xE2, kind: jkIcc, whole: 133 .. 151, body: 149 .. 151),
      JpegSegment(marker: 0xFE, kind: jkComment, whole: 152 .. 156, body: 156 .. 156),
      JpegSegment(marker: 0xDA, kind: jkOther, whole: 157 .. 166, body: 161 .. 166),
    ],
  )

block markerSearch:
  let data =
    Soi & @[0'u8, 0xFF, 0, 0xFF, 0xFF, 0x01, 0xFF, 0xD2, 0xFF, 0xFE, 0, 2] & Scan
  checkPrefixes(
    data,
    [
      JpegSegment(marker: 0x01, kind: jkOther, whole: 6 .. 7, body: 8 .. 7),
      JpegSegment(marker: 0xD2, kind: jkOther, whole: 8 .. 9, body: 10 .. 9),
      JpegSegment(marker: 0xFE, kind: jkComment, whole: 10 .. 13, body: 14 .. 13),
      JpegSegment(marker: 0xDA, kind: jkOther, whole: 14 .. 23, body: 18 .. 23),
    ],
  )

block earlyEnd:
  let empty = @[0xFF'u8, 0xFE, 0, 2]
  for tail in [
    @[0xFF'u8, 0xFE, 0, 0] & Scan,
    @[0xFF'u8, 0xFE, 0, 1] & Scan,
    @[0xFF'u8, 0xFE, 0, 99] & Scan,
    @[0xFF'u8, 0xD9] & Scan,
    @[0xFF'u8, 0xC8, 0, 2] & Scan,
    Soi & Scan,
  ]:
    checkPrefixes(
      Soi & empty & tail,
      [JpegSegment(marker: 0xFE, kind: jkComment, whole: 2 .. 5, body: 6 .. 5)],
    )
  checkPrefixes(@[0xFF'u8, 0xD9] & empty & Scan, [])

block unknownIdentifiers:
  let data =
    Soi & @[0xFF'u8, 0xE1, 0, 7, 0x45, 0x78, 0x69, 0x66, 0] &
    @[0xFF'u8, 0xE1, 0, 8, 0x45, 0x78, 0x69, 0x66, 0, 1] &
    @[0xFF'u8, 0xE3, 0, 8, 0x45, 0x78, 0x69, 0x66, 0, 0] & @[0xFF'u8, 0xE1, 0, 2]
  checkPrefixes(
    data,
    [
      JpegSegment(marker: 0xE1, kind: jkOther, whole: 2 .. 10, body: 6 .. 10),
      JpegSegment(marker: 0xE1, kind: jkOther, whole: 11 .. 20, body: 15 .. 20),
      JpegSegment(marker: 0xE3, kind: jkOther, whole: 21 .. 30, body: 25 .. 30),
      JpegSegment(marker: 0xE1, kind: jkOther, whole: 31 .. 34, body: 35 .. 34),
    ],
  )

proc checkFixture(data: openArray[byte], name: string) =
  var rebuilt = Soi
  var
    after = Soi.len
    sawScan, jfif, adobe: bool
  for s in jpegSegments(data):
    rebuilt.add data.toOpenArray(s.whole.a, s.whole.b)
    after = s.whole.b + 1
    sawScan = s.marker == 0xDA
    jfif = jfif or s.kind == jkJfif
    adobe = adobe or s.kind == jkAdobe
  doAssert sawScan, name & " first SOS"
  # Fixture headers have contiguous segments.
  rebuilt.add data.toOpenArray(after, data.high)
  doAssert rebuilt == @data, name & " reconstructed stream"
  let header = peekJpeg(data)
  doAssert jfif == header.info.jfif, name & " JFIF"
  doAssert adobe == header.info.adobe, name & " Adobe"

block fixtures:
  let dir = currentSourcePath().parentDir / "data" / "jpeg"
  for path in walkFiles(dir / "*.jpg"):
    let data = readFile(path)
    checkFixture(data.toOpenArrayByte(0, data.high), path.extractFilename)
