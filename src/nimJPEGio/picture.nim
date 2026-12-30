## Turns JPEG bytes into a `JpegPicture` that owns its pixels.

import std/importutils
import ./[decoder, decoderstate, metadata, types]

{.push raises: [].}

privateAccess(JpegDecoder)

proc decodeJpeg*(data: openArray[byte], opts = JpegOptions()): JpegPicture =
  ## Decodes a whole JPEG file or stream that carries its own tables into new
  ## pixels, in its stored orientation. The output is RGB unless `opts.output`
  ## says otherwise. Never raises: check the picture with `ok`. A damaged or cut
  ## stream can give a partial picture that is not `ok` but has pixels.
  ## The rows are tightly packed from the top: `opts.stride` and `opts.bottomUp` are
  ## not looked at.
  ## A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
  ## See `JpegPicture.profile` for the source ICC profile.
  ## For `joCmyk`, `picture.inverted` records the ink convention resolved from
  ## `opts.inverted` and the source markers.
  ## The pixels take at most `opts.maxSamples` bytes, and the decode needs working
  ## memory beside them. Running out of memory ends the program: lower the limits in
  ## `opts` for files from strangers.
  result = JpegPicture(output: opts.output)
  var packed = opts
  packed.stride = 0
  packed.bottomUp = false
  var dec: JpegDecoder
  var decoded = decodeJpeg(dec, data, result.pixels, packed)
  if decoded.status == jsBufferSize:
    result.pixels = newSeq[byte](outputSize(decoded.info, packed))
    decoded = decodeJpeg(dec, data, result.pixels, packed)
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
    result.inverted = opts.output == joCmyk and dec.inverted
    discard readIccProfile(data, result.profile)
    # The encoder refuses one under 128 bytes, and a photo must not be refused
    # for its own profile.
    if result.profile.len < IccHeaderSize:
      result.profile = @[]

proc decodeJpeg*(data: string, opts = JpegOptions()): JpegPicture =
  ## Decodes the bytes held in a string, such as the result of `readFile`.
  ## The string holds the file's bytes and is not copied. To decode by path, use
  ## `readJpeg`. The rows are packed from the top as in the byte overload.
  ## The ICC profile is collected as in the byte overload.
  ## For `joCmyk`, `picture.inverted` records the ink convention as in the byte overload.
  decodeJpeg(data.toOpenArrayByte(0, data.high), opts)

proc peekJpeg*(data: string, opts = JpegOptions()): JpegResult =
  ## Peeks at the file bytes held in a string, as the `openArray[byte]` overload does.
  ## To peek by path, use `peekJpegFile`.
  peekJpeg(data.toOpenArrayByte(0, data.high), opts)
