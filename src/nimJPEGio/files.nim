## Reads JPEG input bytes in bounded chunks.

import std/syncio
import ./types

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
