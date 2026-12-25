## Writes encoded JPEG bytes to a file.

import std/syncio
import ./[encodeoptions, encoder, types]

proc writeData(path: string, data: seq[byte]) {.raises: [IOError].} =
  # Unbuffered writes report errors here. Nim's close discards flush errors.
  let file = open(path, fmWrite, bufSize = 0)
  try:
    if writeBytes(file, data, 0, data.len) != data.len:
      raise newException(IOError, "cannot write JPEG file " & path)
  finally:
    close(file)

proc writeJpeg*(
    path: string,
    pixels: openArray[byte],
    width, height: int,
    opts = JpegEncodeOptions(),
): JpegStatus {.raises: [IOError].} =
  ## Encodes pixels in memory, then writes a JPEG file at `path`, replacing
  ## any existing file. Returns `jsOk` on success. An encoding refusal returns
  ## the encoder's status and leaves the path untouched. `pixels` follows
  ## the length rule of `encodeJpeg`, and `opts.stride` and `opts.bottomUp` say
  ## how its rows are stored.
  ## Raises `IOError` if the file cannot be opened or written. A failed write
  ## can leave a partial file. An error the system reports only when the file
  ## is closed (a network disk, say) is not seen. Writing can block on the disk.
  ## The defaults are quality 75 and 4:2:0 chroma sampling. Pixels keep their
  ## supplied orientation. Apply `upright` to a picture from `readJpeg` first
  ## to keep its displayed orientation. With `sharedTables`, the file requires
  ## the separate tables from `writeJpegTables` to decode.
  var data: seq[byte] = @[]
  result = encodeJpeg(pixels, width, height, data, opts)
  if result == jsOk:
    writeData(path, data)

proc writeJpeg*(
    path: string, picture: JpegPicture, opts = JpegEncodeOptions()
): JpegStatus {.raises: [IOError].} =
  ## Writes a picture from `readJpeg` or `decodeJpeg` to a JPEG file, replacing
  ## any existing file. Its size and pixel layout come from the picture, under
  ## the rules of `encodeJpeg` for a `JpegPicture`: `opts.layout`, `opts.stride`
  ## and `opts.bottomUp` are not looked at. Check `picture.ok` first, as a
  ## partial picture is written too.
  ## For `joCmyk`, `picture.inverted` sets the input ink convention and
  ## `opts.inverted` controls how the new JPEG stores the inks.
  ## The orientation is not applied (see `upright`) and metadata is not copied
  ## (see `copySegments`).
  ## A refusal returns the encoder's status and leaves the path untouched. File
  ## errors raise `IOError` as in the call for a buffer of pixels.
  var data: seq[byte] = @[]
  result = encodeJpeg(picture, data, opts)
  if result == jsOk:
    writeData(path, data)
