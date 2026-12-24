## Writes encoded JPEG bytes to a file.

import std/syncio
import ./[encodeoptions, encoder, types]

proc writeJpeg*(
    path: string,
    pixels: openArray[byte],
    width, height: int,
    opts = JpegEncodeOptions(),
): JpegStatus {.raises: [IOError].} =
  ## Encodes pixels in memory, then writes a JPEG file at `path`, replacing
  ## any existing file. Returns `jsOk` on success. An encoding refusal returns
  ## the encoder's status and leaves the path untouched. `pixels` follows
  ## the length rule of `encodeJpeg`.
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
    # Unbuffered writes report errors here. Nim's close discards flush errors.
    let file = open(path, fmWrite, bufSize = 0)
    try:
      if writeBytes(file, data, 0, data.len) != data.len:
        raise newException(IOError, "cannot write JPEG file " & path)
    finally:
      close(file)
