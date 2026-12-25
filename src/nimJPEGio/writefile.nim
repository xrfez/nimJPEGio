## Encodes a JPEG and writes it to a file.

import ./[atomicfile, encodeoptions, encoder, types]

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
  ## The JPEG is written to a new file in the target's folder, which must be
  ## writable, and renamed over the target once it is complete. A symbolic link
  ## stays, and the file it leads to is replaced. A replaced file is a new one:
  ## its permission bits are kept, its owner and access lists are not. A file
  ## that the program may not write to, such as a read-only one, is not replaced
  ## and raises `IOError`. An existing device or pipe is written directly.
  ## Raises `IOError` naming the path if the file cannot be written or
  ## replaced. An old file then keeps its bytes and an absent one stays absent,
  ## but a device or pipe may have taken a part. A program killed while writing
  ## can leave a file named `.jpeg-*.tmp` in the folder. Writing can block on the disk.
  ## The defaults are quality 75 and 4:2:0 chroma sampling. Pixels keep their
  ## supplied orientation. Apply `upright` to a picture from `readJpeg` first
  ## to keep its displayed orientation. With `sharedTables`, the file requires
  ## the separate tables from `writeJpegTables` to decode.
  var data: seq[byte] = @[]
  result = encodeJpeg(pixels, width, height, data, opts)
  if result == jsOk:
    writeOrReplace(path, data)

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
  ## A refusal returns the encoder's status and leaves the path untouched. The
  ## file is replaced as in the call for a buffer of pixels: only by a finished
  ## one, in a folder that must be writable, keeping its permission bits but not
  ## its owner or access lists. A read-only file or a failed write raises
  ## `IOError` and leaves the old file as it was.
  var data: seq[byte] = @[]
  result = encodeJpeg(picture, data, opts)
  if result == jsOk:
    writeOrReplace(path, data)
