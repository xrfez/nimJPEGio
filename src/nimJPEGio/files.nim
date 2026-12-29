## Reads JPEG input bytes in bounded chunks.

import std/syncio
import ./[picture, types]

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
    path: string, opts = JpegOptions(), maxBytes = 1 shl 28
): JpegPicture {.raises: [IOError].} =
  ## Reads and decodes a JPEG file in its stored orientation. Raises `IOError`
  ## if the file cannot be opened or read. The JPEG status accompanies the
  ## pixels, including when a damaged scan gives a partial picture.
  ## Input beyond `maxBytes`, or a negative limit, returns `jsTooLarge`.
  ## The output is RGB unless `opts.output` says otherwise. The rows are tightly
  ## packed from the top: `opts.stride` and `opts.bottomUp` are not looked at.
  ## For `joCmyk`, `picture.inverted` records the ink convention resolved from
  ## `opts.inverted` and the source markers.
  ## File reads can block. While reading, the input buffer can use about twice
  ## `maxBytes`. Process memory can briefly exceed that as the buffer moves.
  ## A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
  ## `profile` holds the ICC chunks joined by `readIccProfile` when there are
  ## pixels and the joined chunks contain at least the 128-byte ICC header.
  var data: seq[byte] = @[]
  let status = readJpegBytes(path, maxBytes, data)
  if status == jsOk:
    result = decodeJpeg(data, opts)
  else:
    result = JpegPicture(status: status, output: opts.output)
