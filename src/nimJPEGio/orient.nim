## Applies EXIF orientation to interleaved 8-bit pixels.

import ./types

{.push raises: [].}

func pixelBytes(width, height, channels, orientation: int): int =
  result = 0
  if width > 0 and height > 0 and channels in [1, 3, 4] and orientation in 0 .. 8:
    if width <= high(int) div height div channels:
      result = width * height * channels

func turnPixels(
    src: openArray[byte],
    width, height, channels, orientation: int,
    dst: var openArray[byte],
) =
  let dstWidth = if orientation >= 5: height else: width
  for y in 0 ..< height:
    for x in 0 ..< width:
      let (dstX, dstY) =
        case orientation
        of 2:
          (width - 1 - x, y)
        of 3:
          (width - 1 - x, height - 1 - y)
        of 4:
          (x, height - 1 - y)
        of 5:
          (y, x)
        of 6:
          (height - 1 - y, x)
        of 7:
          (height - 1 - y, width - 1 - x)
        of 8:
          (y, width - 1 - x)
        else:
          (x, y)
      let
        firstSrc = (y * width + x) * channels
        firstDst = (dstY * dstWidth + dstX) * channels
      for c in 0 ..< channels:
        dst[firstDst + c] = src[firstSrc + c]

proc orientPixels*(
    src: openArray[byte],
    width, height, channels, orientation: int,
    dst: var openArray[byte],
): JpegStatus =
  ## Copies a packed picture with 1, 3 or 4 channels into a separate buffer.
  ## Orientations 0 and 1 copy the pixels in order. Orientations 5..8 swap the axes.
  ## Returns `jsBadSize` for nonpositive or overflowing dimensions, unsupported
  ## channels or an orientation outside 0..8, and `jsBufferSize` if either
  ## buffer is short. A refusal leaves `dst` untouched.
  let size = pixelBytes(width, height, channels, orientation)
  if size == 0:
    result = jsBadSize
  elif src.len < size or dst.len < size:
    result = jsBufferSize
  else:
    turnPixels(src, width, height, channels, orientation, dst)
    result = jsOk

func upright*(picture: JpegPicture): JpegPicture =
  ## Returns the picture in display order with orientation 1. Orientations 5..8
  ## swap its width and height. The status and stored-axis metadata stay intact.
  ## Orientation 0 becomes 1 whatever the layout.
  ## For orientations other than 0 and 1, returns the picture as supplied if
  ## the layout is invalid or the picture lacks pixels required for the turn.
  let size =
    pixelBytes(picture.width, picture.height, picture.channels, picture.orientation)
  if picture.orientation in 0 .. 1:
    result = picture
    result.orientation = 1
  elif size == 0 or picture.pixels.len < size:
    result = picture
  else:
    result = JpegPicture(
      status: picture.status,
      info: picture.info,
      width: picture.width,
      height: picture.height,
      channels: picture.channels,
      orientation: 1,
      pixels: newSeq[byte](size),
    )
    turnPixels(
      picture.pixels, picture.width, picture.height, picture.channels,
      picture.orientation, result.pixels,
    )
    if picture.orientation >= 5:
      swap(result.width, result.height)
