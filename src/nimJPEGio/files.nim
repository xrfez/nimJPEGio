## Reads JPEG input bytes in bounded chunks.

import std/syncio
import ./[decoder, decoderstate, types]

proc readJpegBytes*(
    path: string, maxBytes: int, data: var seq[byte]
): JpegStatus {.raises: [IOError].} =
  ## Reads into an empty buffer, probing one byte past the limit for EOF.
  result = jsTooLarge
  if maxBytes >= 0:
    let file = open(path, bufSize = 0)
    try:
      var chunkSize = 4096
      while data.len < maxBytes:
        let
          offset = data.len
          size = min(chunkSize, maxBytes - offset)
        data.setLen(offset + size)
        let count = readBytes(file, data, offset, size)
        if count < size:
          data.setLen(offset + count)
          return jsOk
        chunkSize = min(chunkSize * 2, 65536)
      var extra: array[1, byte]
      if readBytes(file, extra, 0, extra.len) == 0:
        result = jsOk
    finally:
      close(file)

{.push raises: [].}

proc readJpeg*(
    path: string, opts = JpegOptions(output: joRgb), maxBytes = 1 shl 28
): JpegPicture {.raises: [IOError].} =
  ## Reads and decodes a JPEG file in its stored orientation. Raises `IOError`
  ## if the file cannot be opened or read. The JPEG status accompanies the
  ## pixels, including when a damaged scan gives a partial picture.
  ## Input beyond `maxBytes`, or a negative limit, returns `jsTooLarge`.
  ## The default output is RGB. Supplied options replace the default object,
  ## so `JpegOptions(scale: jscHalf)` selects half-size stored components.
  ## File reads can block. While reading, the input buffer can use about twice
  ## `maxBytes`. Process memory can briefly exceed that as the buffer moves.
  ## A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
  var data: seq[byte] = @[]
  result.status = readJpegBytes(path, maxBytes, data)
  if result.status == jsOk:
    var dec: JpegDecoder
    var decoded = decodeJpeg(dec, data, result.pixels, opts)
    if decoded.status == jsBufferSize:
      result.pixels = newSeq[byte](outputSize(decoded.info, opts))
      decoded = decodeJpeg(dec, data, result.pixels, opts)
    result.status = decoded.status
    result.info = decoded.info
    result.orientation = decoded.info.orientation
    if decoded.written == 0:
      result.pixels = @[] # `setLen(0)` would keep the capacity
    else:
      result.pixels.setLen(decoded.written)
      result.width = outputWidth(decoded.info, opts.scale)
      result.height = outputHeight(decoded.info, opts.scale)
      result.channels = outputChannels(decoded.info, opts.output)
