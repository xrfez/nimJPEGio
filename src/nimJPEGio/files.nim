## Reads JPEG input bytes in bounded chunks.

import std/syncio
import ./[decoder, picture, types]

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
  ## See `JpegPicture.profile` for the source ICC profile.
  var data: seq[byte] = @[]
  let status = readJpegBytes(path, maxBytes, data)
  if status == jsOk:
    result = decodeJpeg(data, opts)
  else:
    result = JpegPicture(status: status, output: opts.output)

proc readJpegHeaders(
    path: string, opts: JpegOptions, maxBytes: int, data: var seq[byte]
): JpegResult {.raises: [IOError].} =
  ## Leaves the prefix used for the peek in an initially empty buffer.
  result.status = jsTooLarge
  if maxBytes >= 0:
    let file = open(path, bufSize = 0)
    try:
      var size = min(64 * 1024, maxBytes)
      while size > 0:
        let offset = data.len
        data.setLen(offset + size)
        let count = readBytes(file, data, offset, size)
        data.setLen(offset + count)
        var needsMore: bool
        let header = peekJpegPrefix(data, opts, needsMore)
        if count < size or not needsMore:
          return header
        size = min(data.len, maxBytes - data.len)
    except IOError as e:
      raise newException(IOError, "Cannot read " & path & ": " & e.msg, e)
    finally:
      close(file)

proc peekJpegFile*(
    path: string, opts = JpegOptions(), maxBytes = 1 shl 28
): JpegResult {.raises: [IOError].} =
  ## Reads a file's header without decoding pixels. Reads up to 64 KiB first,
  ## then doubles the prefix until the first scan header, end of image, EOF or
  ## a final refusal. Gives the same header and status as `peekJpeg` on the file's bytes,
  ## with `jfUnknown` possible for other formats when `maxBytes` is below 64.
  ## Returns `jsTooLarge` if the header cannot be settled within `maxBytes` bytes
  ## or the limit is negative. The end of the file is not looked for at the limit
  ## itself, so a file of exactly `maxBytes` bytes cut within its headers gives
  ## `jsTooLarge`.
  ## File reads can block. A file whose headers never end is read to `maxBytes`
  ## and can take about three times that in memory. Use a small `maxBytes` for
  ## files from strangers. Raises `IOError` naming `path` for file errors.
  var data: seq[byte] = @[]
  result = readJpegHeaders(path, opts, maxBytes, data)
