## Checks EXIF orientation updates, reader agreement and byte preservation.
## Removing the segment, TIFF, IFD0 and entry checks individually caused failures.
## Changing first-segment or first-tag precedence, byte order, value width,
## or skipping the write also caused failures. Bounding the Exif segment by the
## end of the block instead of its own end failed on a cut segment with a comment
## after it.

import std/[assertions, os, random]
import nimJPEGio/[exif, segmentbuild, segmentwalk, types]

const
  Soi = @[0xFF'u8, 0xD8]
  Comment = @[0xFF'u8, 0xFE, 0, 5, 7, 0xFF, 8]
  OtherApp1 = @[0xFF'u8, 0xE1, 0, 8, 69, 120, 105, 102, 0, 1]
  TiffStart = 10
  ValueStart = 18
  Short = 3
  Long = 4
  Orientation = 0x0112

func bytes(s: string): seq[byte] =
  for c in s:
    result.add byte(c)

func word(value: uint32, size: int, little: bool): seq[byte] =
  for i in 0 ..< size:
    let shift =
      if little:
        i
      else:
        size - 1 - i
    result.add byte((value shr (8 * shift)) and 255)

func header(little: bool, offset = 8'u32): seq[byte] =
  let order = if little: "II" else: "MM"
  result = bytes(order) & word(42, 2, little) & word(offset, 4, little)

func entry(
    little: bool, value: uint32, kind = Short, count = 1'u32, tag = Orientation
): seq[byte] =
  result =
    word(uint32(tag), 2, little) & word(uint32(kind), 2, little) & word(
      count, 4, little
    )
  if kind == Short:
    result.add word(value, 2, little)
    result.add [0xCA'u8, 0xFE]
  else:
    result.add word(value, 4, little)

func directory(little: bool, entries: openArray[seq[byte]]): seq[byte] =
  result = header(little) & word(uint32(entries.len), 2, little)
  for item in entries:
    result.add item
  result.add [0'u8, 0, 0, 0]

proc framed(tiff: openArray[byte]): seq[byte] =
  doAssert addExif(result, tiff) == jsOk

proc readFirstExif(segments: seq[byte]): JpegInfo =
  let jpeg = Soi & segments
  for item in jpegSegments(jpeg):
    if item.kind == jkExif:
      readExif(result, jpeg.toOpenArray(item.body.a, item.body.b))
      break

proc expect(
    input, expected: seq[byte], orientation: int, status: JpegStatus, label: string
) =
  var segments = input
  let actual = setOrientation(segments, orientation)
  doAssert actual == status, label & " status " & $actual
  doAssert segments == expected, label & " bytes"
  if status == jsOk:
    let value = readFirstExif(segments).orientation
    doAssert value == orientation or (orientation == 1 and value == 0),
      label & " readback " & $value

proc expectPatch(input: seq[byte], start, size: int, little: bool, label: string) =
  for orientation in 1 .. 8:
    var expected = input
    for i, b in word(uint32(orientation), size, little):
      expected[start + i] = b
    expect(input, expected, orientation, jsOk, label & " to " & $orientation)

proc expectUnreadable(tiff: openArray[byte], label: string) =
  let input = framed(tiff)
  expect(input, input, 1, jsOk, label & " upright")
  expect(input, input, 8, jsBadMetadata, label & " rotated")

block noExif:
  for prefix in [newSeq[byte](), Comment & OtherApp1]:
    expect(prefix, prefix, 1, jsOk, "no Exif upright")
    for orientation in 2 .. 8:
      var minimal = directory(true, [entry(true, uint32(orientation))])
      minimal[ValueStart + 2] = 0
      minimal[ValueStart + 3] = 0
      let extra = @[0xFF'u8, 0xE1, 0, 34] & bytes("Exif\0\0") & minimal
      doAssert extra.len == 36, "minimal Exif framing"
      expect(prefix, prefix & extra, orientation, jsOk, "append minimal Exif")

block framing:
  let valid = framed(directory(true, [entry(true, 6)]))
  for orientation in [-1, 0, 9]:
    expect(
      valid, valid, orientation, jsBadMetadata, "invalid orientation " & $orientation
    )
  for invalid in [
    valid[0 ..^ 2],
    @[0xFF'u8, 0xD9],
    @[0xFF'u8, 0xE0, 0, 7] & bytes("JFIF\0"),
    @[0xFF'u8, 0xEE, 0, 7] & bytes("Adobe"),
    valid & @[0'u8],
  ]:
    doAssert validateSegments(invalid) == jsBadMetadata
    for orientation in [1, 8]:
      expect(invalid, invalid, orientation, jsBadMetadata, "invalid segments")

block readable:
  for little in [true, false]:
    let single = framed(directory(little, [entry(little, 6)]))
    expectPatch(single, TiffStart + ValueStart, 2, little, "SHORT")
    let long = framed(directory(little, [entry(little, 0x12345678, Long)]))
    expectPatch(long, TiffStart + ValueStart, 4, little, "LONG with invalid old value")
    let prefix = Comment & OtherApp1
    let second = framed(directory(not little, [entry(not little, 3)]))
    expectPatch(
      prefix & single & second,
      prefix.len + TiffStart + ValueStart,
      2,
      little,
      "first of two Exif segments",
    )
    let afterOther = framed(
      directory(little, [entry(little, 64, tag = 0x0100), entry(little, 7, Long)])
    )
    expectPatch(afterOther, TiffStart + ValueStart + 12, 4, little, "second IFD0 entry")
    var delayed = header(little, 14) & @[1'u8, 2, 3, 4, 5, 6]
    delayed.add directory(little, [entry(little, 6)])[8 ..^ 1]
    expectPatch(
      framed(delayed), TiffStart + ValueStart + 6, 2, little, "nondefault IFD0"
    )

block unreadable:
  for little in [true, false]:
    expectUnreadable(directory(little, []), "absent tag")
    expectUnreadable(directory(little, [entry(little, 6, tag = 0x0100)]), "other tag")
    for kind in [Short, Long]:
      for count in [0'u32, 2]:
        expectUnreadable(
          directory(little, [entry(little, 6, kind, count)]), "count " & $count
        )
    expectUnreadable(directory(little, [entry(little, 6, 5)]), "wrong type")
    let single = directory(little, [entry(little, 6)])
    for cut in 0 ..< 22:
      expectUnreadable(single[0 ..< cut], "TIFF cut at " & $cut)
      let followed = framed(single[0 ..< cut]) & Comment
      expect(followed, followed, 1, jsOk, "followed cut upright " & $cut)
      expect(followed, followed, 8, jsBadMetadata, "followed cut rotated " & $cut)
    expectUnreadable(
      header(little, 7) & @[1'u8] & entry(little, 6), "IFD0 below header"
    )
    for offset in [26'u32, 0xFFFFFFFF'u32]:
      var bad = single
      bad[4 .. 7] = word(offset, 4, little)
      expectUnreadable(bad, "IFD0 offset " & $offset)
    var badOrder = single
    badOrder[0] = 0
    expectUnreadable(badOrder, "bad byte order")
    var badMagic = single
    badMagic[2 .. 3] = word(43, 2, little)
    expectUnreadable(badMagic, "bad TIFF magic")
    let next = framed(single)
    let first = framed([])
    expect(first & next, first & next, 1, jsOk, "unreadable first Exif only")
    expect(first & next, first & next, 8, jsBadMetadata, "ignore second Exif")

block damagedDirectories:
  for little in [true, false]:
    let good = entry(little, 7)
    let duplicate = framed(directory(little, [good, entry(little, 4, Long)]))
    doAssert readFirstExif(duplicate).exif == jeDamaged
    expectPatch(duplicate, TiffStart + ValueStart, 2, little, "first duplicate tag")
    expectUnreadable(
      directory(little, [entry(little, 6, count = 2), good]),
      "unreadable first duplicate tag",
    )
    let largeCount = header(little) & word(65_535, 2, little)
    expectUnreadable(header(little) & @[0'u8, 0] & good, "zero directory count")
    expectUnreadable(largeCount, "huge count without entries")
    let partial = framed(largeCount & good & @[0xAA'u8])
    doAssert readFirstExif(partial).exif == jeDamaged
    expectPatch(partial, TiffStart + ValueStart, 2, little, "huge count with one entry")

block fixtures:
  let dataDir = currentSourcePath().parentDir / "data" / "meta"
  for (name, little, oldValue) in [("camera.jpg", true, 6), ("motorola.jpg", false, 3)]:
    let jpeg = bytes(readFile(dataDir / name))
    var found = false
    for item in jpegSegments(jpeg):
      if item.kind == jkExif:
        let input = jpeg[item.whole]
        doAssert readFirstExif(input).orientation == oldValue, name & " initial value"
        expectPatch(input, item.body.a - item.whole.a + ValueStart, 2, little, name)
        found = true
        break
    doAssert found, name & " Exif segment"

block changedBlocks:
  var rng = initRand(0x0112)
  for i in 0 ..< 6_000:
    let little = i mod 2 == 0
    var tiff = directory(
      little, [entry(little, 6, Short + i mod 2), entry(little, 7, tag = 0x0100)]
    )
    tiff.add newSeq[byte](rng.rand(32))
    for j in 0 .. rng.rand(5):
      tiff[rng.rand(tiff.high)] = byte(rng.rand(255))
    if i mod 3 == 0:
      tiff.setLen(rng.rand(tiff.high))
    let input = framed(tiff)
    var segments = input
    let orientation = rng.rand(-1 .. 9)
    let label = "changed TIFF " & $i
    case setOrientation(segments, orientation)
    of jsOk:
      doAssert orientation in 1 .. 8, label & " accepted invalid orientation"
      doAssert segments.len == input.len, label & " length"
      let value = readFirstExif(segments).orientation
      doAssert value == orientation or (orientation == 1 and value == 0),
        label & " readback " & $value
    of jsBadMetadata:
      doAssert segments == input, label & " modified on refusal"
    else:
      doAssert false, label & " unexpected status"
