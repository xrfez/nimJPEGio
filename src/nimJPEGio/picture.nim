## Turns JPEG bytes into a `JpegPicture` that owns its pixels.

import ./[decoder, decoderstate, types]

{.push raises: [].}

proc decodeJpeg*(data: openArray[byte], opts = JpegOptions()): JpegPicture =
  ## Decodes a whole JPEG file or stream that carries its own tables into new
  ## pixels, in its stored orientation. The output is RGB unless `opts.output`
  ## says otherwise. Never raises: check the picture with `ok`. A damaged or cut
  ## stream can give a partial picture that is not `ok` but has pixels.
  ## A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
  ## The pixels take at most `opts.maxSamples` bytes, and the decode needs working
  ## memory beside them. Running out of memory ends the program: lower the limits in
  ## `opts` for files from strangers.
  result = JpegPicture(output: opts.output)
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

proc decodeJpeg*(data: string, opts = JpegOptions()): JpegPicture =
  ## Decodes the bytes held in a string, such as the result of `readFile`.
  ## The string is not copied. It is the file's contents, not its path: use
  ## `readJpeg` for a path.
  decodeJpeg(data.toOpenArrayByte(0, data.high), opts)

proc peekJpeg*(data: string, opts = JpegOptions()): JpegResult =
  ## Peeks at the bytes held in a string, not at a path; see the `openArray[byte]`
  ## overload.
  peekJpeg(data.toOpenArrayByte(0, data.high), opts)
