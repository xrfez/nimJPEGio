## Checks packed EXIF orientations, refusal without writes, and upright pictures.
## Seen to fail with the mapping reduced to a copy, the dimension and buffer
## guards removed, or the orientation and dimension updates removed from upright.
## Also failed with orientation 6 transposed, the identity copy bypassed, the
## output axes kept in stored order, a block unclamped or a column skipped, the
## channel dispatch omitted, the tail copied, or upright always applying orientation 5.
## Shrinking the large picture to 200 by 150 still failed an unclamped last
## block and orientations 5 to 8 left on the stored axes.
## Two channels turned as four (the dispatch without them) failed "orientPixels bytes".

import std/assertions
import nimJPEGio

const Orders = [
  [0, 1, 2, 3, 4, 5],
  [0, 1, 2, 3, 4, 5],
  [2, 1, 0, 5, 4, 3],
  [5, 4, 3, 2, 1, 0],
  [3, 4, 5, 0, 1, 2],
  [0, 3, 1, 4, 2, 5],
  [3, 0, 4, 1, 5, 2],
  [5, 2, 4, 1, 3, 0],
  [2, 5, 1, 4, 0, 3],
]

proc referenceTurn(src: openArray[byte], w, h, channels, orientation: int): seq[byte] =
  # EXIF's orientation table maps stored coordinates to displayed coordinates.
  let dstWidth = if orientation in 5 .. 8: h else: w
  result = newSeq[byte](w * h * channels)
  for y in 0 ..< h:
    for x in 0 ..< w:
      let (u, v) =
        case orientation
        of 2:
          (w - 1 - x, y)
        of 3:
          (w - 1 - x, h - 1 - y)
        of 4:
          (x, h - 1 - y)
        of 5:
          (y, x)
        of 6:
          (h - 1 - y, x)
        of 7:
          (h - 1 - y, w - 1 - x)
        of 8:
          (y, w - 1 - x)
        else:
          (x, y)
      let fromByte = (y * w + x) * channels
      let toByte = (v * dstWidth + u) * channels
      for c in 0 ..< channels:
        result[toByte + c] = src[fromByte + c]

proc checkOrientations(w, h, channels: int) =
  const Tail = [253'u8, 35, 87, 210]
  let size = w * h * channels
  var picture =
    JpegPicture(width: w, height: h, channels: channels, pixels: newSeq[byte](size))
  for i in 0 ..< size:
    picture.pixels[i] = byte((i xor (i shr 8) xor (i shr 16)) and 255)
  picture.pixels.add [16'u8, 91, 118, 204]
  var dst = newSeq[byte](size)
  dst.add Tail
  for orientation in 0 .. 8:
    let label =
      $w & "x" & $h & ", channels " & $channels & ", orientation " & $orientation
    let expected = referenceTurn(picture.pixels, w, h, channels, orientation)
    for i in 0 ..< size:
      dst[i] = not expected[i]
    doAssert orientPixels(picture.pixels, w, h, channels, orientation, dst) == jsOk,
      label
    doAssert dst.toOpenArray(0, size - 1) == expected, "orientPixels bytes: " & label
    doAssert dst.toOpenArray(size, dst.high) == Tail,
      "bytes after the picture: " & label

    picture.orientation = orientation
    let turned = upright(picture)
    let dimensions =
      if orientation in 5 .. 8:
        (h, w)
      else:
        (w, h)
    doAssert (turned.width, turned.height) == dimensions, "upright dimensions: " & label
    if orientation in 0 .. 1:
      doAssert turned.pixels == picture.pixels, "upright copy: " & label
    else:
      doAssert turned.pixels == expected, "upright bytes: " & label

block mappings:
  for channels in 1 .. 4:
    for w in 1 .. 40:
      for h in 1 .. 40:
        checkOrientations(w, h, channels)

block refusals:
  let src = [1'u8, 2, 3, 4, 5, 6]
  for (w, h, channels, orientation, label) in [
    (0, 2, 1, 1, "zero width"),
    (3, 0, 1, 1, "zero height"),
    (-3, 2, 1, 1, "negative width"),
    (3, -2, 1, 1, "negative height"),
    (0, 0, 1, 1, "zero dimensions"),
    (-3, -2, 1, 1, "negative dimensions"),
    (3, 2, 0, 1, "zero channels"),
    (3, 2, 5, 1, "five channels"),
    (3, 2, 1, -1, "orientation below zero"),
    (3, 2, 1, 9, "orientation above eight"),
    (high(int), 2, 1, 1, "pixel count overflow"),
    (high(int) div 2, 1, 4, 1, "sample count overflow"),
  ]:
    var dst = [99'u8, 99, 99, 99, 99, 99]
    doAssert orientPixels(src, w, h, channels, orientation, dst) == jsBadSize, label
    doAssert dst == [99'u8, 99, 99, 99, 99, 99], label & " wrote pixels"

  var shortDst = [99'u8, 99, 99, 99, 99]
  doAssert orientPixels(src, 3, 2, 1, 6, shortDst) == jsBufferSize, "short destination"
  doAssert shortDst == [99'u8, 99, 99, 99, 99], "short destination wrote pixels"

  var dst = [99'u8, 99, 99, 99, 99, 99]
  doAssert orientPixels([1'u8, 2, 3, 4, 5], 3, 2, 1, 6, dst) == jsBufferSize,
    "short source"
  doAssert dst == [99'u8, 99, 99, 99, 99, 99], "short source wrote pixels"

block uprightPictures:
  let pixels = @[0'u8, 1, 2, 3, 4, 5]
  for orientation, order in Orders:
    let info = JpegInfo(
      width: 3,
      height: 2,
      orientation: orientation,
      density: JpegDensity(x: 100, y: 150, unit: juInch),
    )
    let picture = JpegPicture(
      status: jsTruncated,
      info: info,
      width: 3,
      height: 2,
      channels: 1,
      orientation: orientation,
      pixels: pixels,
    )
    let turned = upright(picture)
    let (w, h) =
      if orientation >= 5:
        (2, 3)
      else:
        (3, 2)
    doAssert (turned.width, turned.height, turned.channels) == (w, h, 1),
      "upright dimensions"
    doAssert turned.orientation == 1, "upright orientation"
    doAssert turned.info == info and turned.status == jsTruncated, "upright facts"
    for i, pixel in order:
      doAssert turned.pixels[i] == byte(pixel), "upright pixels for " & $orientation
    doAssert upright(turned) == turned, "upright is idempotent"
    doAssert picture.pixels == pixels and picture.orientation == orientation,
      "upright preserves its input"

  let short =
    JpegPicture(width: 3, height: 2, channels: 1, orientation: 6, pixels: @[1'u8])
  doAssert upright(short) == short, "upright short pixels"
  let invalid =
    JpegPicture(width: 3, height: 2, channels: 1, orientation: 9, pixels: pixels)
  doAssert upright(invalid) == invalid, "upright invalid orientation"

block largeMappings:
  # Above the 1..40 sweep, and not a multiple of 32, so the last swapped block is short.
  for channels in 1 .. 4:
    checkOrientations(200, 150, channels)
