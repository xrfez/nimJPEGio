## Applies EXIF orientation to interleaved 8-bit pixels.

import ./types

{.push raises: [].}

type SourceOrder = object
  # start is the source byte offset of the top-left output pixel.
  # xStep and yStep are signed byte strides for a step right or down in the output.
  start, xStep, yStep: int

const BlockColumns = 32 ## Columns grouped on an axis swap, so source rows stay in cache.

func pixelBytes(width, height, channels, orientation: int): int =
  result = 0
  if width > 0 and height > 0 and channels in 1 .. 4 and orientation in 0 .. 8:
    if width <= high(int) div height div channels:
      result = width * height * channels

func copyTurn[channels: static int](
    src: openArray[byte],
    dst: var openArray[byte],
    width, height, blockWidth: int,
    order: SourceOrder,
) =
  let dstStride = width * channels
  # Columns in the output are source rows for turns that swap the axes.
  # Completing each group before moving on keeps those source rows in cache.
  var firstColumn = 0
  while firstColumn < width:
    let endColumn = firstColumn + min(blockWidth, width - firstColumn)
    for y in 0 ..< height:
      let fromRow = order.start + y * order.yStep
      let toRow = y * dstStride
      # Both buffers hold the full picture. Each stride walks one axis of that
      # validated rectangle, so the byte offsets and their steps fit in int.
      when not defined(jpegChecked):
        {.push boundChecks: off, overflowChecks: off.}
      for x in firstColumn ..< endColumn:
        let fromByte = fromRow + x * order.xStep
        let toByte = toRow + x * channels
        for c in 0 ..< channels:
          dst[toByte + c] = src[fromByte + c]
      when not defined(jpegChecked):
        {.pop.}
    firstColumn = endColumn

func turnPixels(
    src: openArray[byte],
    width, height, channels, orientation, size: int,
    dst: var openArray[byte],
) =
  if orientation in 0 .. 1:
    moveMem(addr dst[0], addr src[0], size)
  else:
    let row = width * channels
    # Read from the stored corner that becomes the top left, in display order.
    let order =
      case orientation
      of 2:
        SourceOrder(start: row - channels, xStep: -channels, yStep: row)
      of 3:
        SourceOrder(start: size - channels, xStep: -channels, yStep: -row)
      of 4:
        SourceOrder(start: size - row, xStep: channels, yStep: -row)
      of 5:
        SourceOrder(start: 0, xStep: row, yStep: channels)
      of 6:
        SourceOrder(start: size - row, xStep: -row, yStep: channels)
      of 7:
        SourceOrder(start: size - channels, xStep: -row, yStep: -channels)
      else:
        SourceOrder(start: row - channels, xStep: row, yStep: -channels) # 8
    let swapsAxes = orientation >= 5
    let (w, h) =
      if swapsAxes:
        (height, width)
      else:
        (width, height)
    let blockWidth = if swapsAxes: BlockColumns else: w
    case channels
    of 1:
      copyTurn[1](src, dst, w, h, blockWidth, order)
    of 2:
      copyTurn[2](src, dst, w, h, blockWidth, order)
    of 3:
      copyTurn[3](src, dst, w, h, blockWidth, order)
    else:
      copyTurn[4](src, dst, w, h, blockWidth, order)

proc orientPixels*(
    src: openArray[byte],
    width, height, channels, orientation: int,
    dst: var openArray[byte],
): JpegStatus =
  ## Copies a packed picture with 1 to 4 channels into `dst`; `src` is only read.
  ## `src` and `dst` must not overlap. Orientations 0 and 1 copy the pixels in
  ## order. Orientations 5..8 swap the axes.
  ## Returns `jsBadSize` for nonpositive or overflowing dimensions, unsupported
  ## channels or an orientation outside 0..8, and `jsBufferSize` if either
  ## buffer is short. A refusal leaves `dst` untouched.
  let size = pixelBytes(width, height, channels, orientation)
  if size == 0:
    result = jsBadSize
  elif src.len < size or dst.len < size:
    result = jsBufferSize
  else:
    turnPixels(src, width, height, channels, orientation, size, dst)
    result = jsOk

func upright*(picture: JpegPicture): JpegPicture =
  ## Returns the picture in display order with orientation 1. Orientations 5..8
  ## swap its width and height. The status, ICC profile, ink convention and stored-axis
  ## metadata stay intact.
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
      output: picture.output,
      inverted: picture.inverted,
      pixels: newSeq[byte](size),
      profile: picture.profile,
    )
    turnPixels(
      picture.pixels, picture.width, picture.height, picture.channels,
      picture.orientation, size, result.pixels,
    )
    if picture.orientation >= 5:
      swap(result.width, result.height)
