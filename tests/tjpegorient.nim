## Checks packed EXIF orientations, refusal without writes, and upright pictures.
## Seen to fail with the mapping reduced to a copy, the dimension and buffer
## guards removed, or the orientation and dimension updates removed from upright.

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

block mappings:
  for channels in [1, 3, 4]:
    var src = newSeq[byte](6 * channels)
    for i in 0 ..< src.len:
      src[i] = byte(i)
    for orientation, order in Orders:
      let label = "orientation " & $orientation & " with " & $channels & " channels"
      var dst = newSeq[byte](src.len + 1)
      dst[^1] = 255
      doAssert orientPixels(src, 3, 2, channels, orientation, dst) == jsOk, label
      for i, pixel in order:
        for c in 0 ..< channels:
          doAssert dst[i * channels + c] == byte(pixel * channels + c), label
      doAssert dst[^1] == 255, "bytes after the picture"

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
    (3, 2, 2, 1, "two channels"),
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
