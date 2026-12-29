## Encodes a JPEG and writes it to a file.

import ./[atomicfile, encodeoptions, encoder, types]

proc writeJpeg*(
    path: string,
    pixels: openArray[byte],
    width, height: int,
    opts = JpegEncodeOptions(),
): JpegStatus {.raises: [IOError].} =
  ## Encodes pixels in memory, then writes a JPEG file at `path`.
  ## Returns `jsOk` on success. An encoding refusal returns the encoder's status
  ## and leaves the path untouched. `pixels` follows the length rule of
  ## `encodeJpeg`, and `opts.stride` and `opts.bottomUp` say how its rows are stored.
  ## For an ordinary path, the JPEG is written to a new file in the target's
  ## folder, which must be writable. The completed file replaces the target with
  ## a rename. A symbolic link stays in place and its target is replaced. The
  ## replacement keeps the permission bits and gets its own owner and access lists.
  ## A file that the program may not write to raises `IOError`. Devices, pipes and
  ## paths that name open descriptors such as `/dev/stdout` are written directly,
  ## including through symbolic links.
  ## Raises `IOError` naming the path if the file cannot be written or
  ## replaced. A failed replacement leaves the old bytes in place or the path
  ## absent. A failed direct write can leave part of the JPEG in the open file.
  ## A program killed during replacement can leave a file named `.jpeg-*.tmp` in
  ## the folder. Writing can block on the disk. On POSIX, a named pipe that
  ## nobody reads makes the call wait in `open` until a reader comes.
  ## The defaults are quality 75 and 4:2:0 chroma sampling. Pixels keep their
  ## supplied orientation. Apply `upright` to a picture from `readJpeg` first
  ## to keep its displayed orientation. With `sharedTables`, the file requires
  ## the separate tables from `writeJpegTables` to decode.
  var data: seq[byte] = @[]
  result = encodeJpeg(pixels, width, height, data, opts)
  if result == jsOk:
    writeOrReplace(path, data)

proc writeJpeg*(
    enc: var JpegEncoder, path: string, picture: JpegPicture, opts = JpegEncodeOptions()
): JpegStatus {.raises: [IOError].} =
  ## Writes a picture from `readJpeg` or `decodeJpeg` to a JPEG file.
  ## Its size and pixel layout come from the picture, under the rules of
  ## `encodeJpeg` for a `JpegPicture`: `opts.layout`, `opts.stride`
  ## and `opts.bottomUp` are not looked at. Check `picture.ok` first, as a
  ## partial picture is written too.
  ## For `joCmyk`, `picture.inverted` sets the input ink convention and
  ## `opts.inverted` controls how the new JPEG stores the inks.
  ## Pass `upright(picture)` to apply its orientation. The ICC profile follows
  ## the same rules as `encodeJpeg`. Set `picture.profile = @[]` to omit it.
  ## Use `copySegments` to explicitly copy metadata such as EXIF or XMP.
  ## A refusal returns the encoder's status and leaves the path untouched.
  ## Replacement, direct writes and `IOError` follow the same rules as the call
  ## for a buffer of pixels.
  var data: seq[byte] = @[]
  result = encodeJpeg(enc, picture, data, opts)
  if result == jsOk:
    writeOrReplace(path, data)

proc writeJpeg*(
    path: string, picture: JpegPicture, opts = JpegEncodeOptions()
): JpegStatus {.raises: [IOError].} =
  ## Writes a picture using a temporary workspace. The overload with a
  ## `JpegEncoder` has the same profile, input and file replacement rules.
  var enc: JpegEncoder
  result = writeJpeg(enc, path, picture, opts)
