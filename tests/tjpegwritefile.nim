## Seen to fail with altered JPEG bytes for each layout, an append in place of
## replacement, and swapped dimensions on readback. Opening on refusal touched
## paths for a zero width, short input and an unsupported stored colour.
## Ignoring open errors, buffering the full-device write, and ignoring a
## short count from `fwrite` also failed. Replacing `close(file)` with
## `discard` left an entry in `/proc/self/fd` after a good write and after
## a failed write.

import std/[assertions, os, sequtils, strutils, tempfiles]
when defined(linux):
  from std/posix import access, F_OK
  from std/syncio import File
  import std/algorithm
import nimJPEGio

const Rgb = [12'u8, 34, 56, 78, 90, 123]

when defined(linux):
  # Return a partial write without setting the stream error flag.
  {.passL: "-Wl,--wrap=fwrite".}
  var shortenNextWrite = false

  proc realFwrite(
    data: pointer, size, count: csize_t, file: File
  ): csize_t {.importc: "__real_fwrite", cdecl, raises: [].}

  proc wrapFwrite(
      data: pointer, size, count: csize_t, file: File
  ): csize_t {.exportc: "__wrap_fwrite", cdecl, raises: [].} =
    let requested =
      if shortenNextWrite:
        count - 1
      else:
        count
    shortenNextWrite = false
    result = realFwrite(data, size, requested, file)

  proc checkShortWrite(path: string) =
    var expected: seq[byte] = @[]
    doAssert encodeJpeg(Rgb, 2, 1, expected) == jsOk
    shortenNextWrite = true
    try:
      doAssertRaises IOError:
        discard writeJpeg(path, Rgb, 2, 1)
    finally:
      shortenNextWrite = false
    doAssert readFile(path).mapIt(byte(it)) == expected[0 .. ^2],
      "short write did not leave the expected prefix"

  proc descriptorEntries(): seq[string] =
    for _, name in walkDir("/proc/self/fd", relative = true):
      result.add(name)
    result.sort()

proc checkBytes(path: string, pixels: openArray[byte], opts: JpegEncodeOptions) =
  var expected: seq[byte] = @[]
  doAssert encodeJpeg(pixels, 2, 1, expected, opts) == jsOk
  doAssert writeJpeg(path, pixels, 2, 1, opts) == jsOk
  doAssert readFile(path).mapIt(byte(it)) == expected,
    "file differs from encodeJpeg for " & $opts.layout & " at quality " & $opts.quality

proc checkReplacement(path: string) =
  writeFile(path, repeat("old", 1024))
  var expected: seq[byte] = @[]
  doAssert encodeJpeg(Rgb, 2, 1, expected) == jsOk
  doAssert writeJpeg(path, Rgb, 2, 1) == jsOk
  doAssert readFile(path).mapIt(byte(it)) == expected, "old file was not replaced"

proc checkRefusal(
    dir: string,
    pixels: openArray[byte],
    width: int,
    opts: JpegEncodeOptions,
    status: JpegStatus,
) =
  let
    existing = dir / "existing.jpg"
    missing = dir / "missing.jpg"
    original = "\x00old\xFF"
  writeFile(existing, original)
  doAssert writeJpeg(existing, pixels, width, 1, opts) == status
  doAssert readFile(existing) == original,
    "refusal touched existing file (" & $status & ")"
  doAssert writeJpeg(missing, pixels, width, 1, opts) == status
  doAssert not fileExists(missing), "refusal created a file (" & $status & ")"

block fileOutcomes:
  let dir = createTempDir("jpegwritefile", "")
  try:
    checkBytes(dir / "grey.jpg", [12'u8, 78], JpegEncodeOptions(layout: jlGrey))
    checkBytes(dir / "rgb.jpg", Rgb, JpegEncodeOptions())
    checkBytes(
      dir / "cmyk.jpg",
      [12'u8, 34, 56, 78, 90, 123, 145, 167],
      JpegEncodeOptions(layout: jlCmyk),
    )
    checkBytes(dir / "clamped.jpg", Rgb, JpegEncodeOptions(quality: -1))
    checkReplacement(dir / "replace.jpg")

    checkRefusal(dir, Rgb, 0, JpegEncodeOptions(), jsBadSize)
    checkRefusal(dir, [12'u8], 2, JpegEncodeOptions(), jsBufferSize)
    checkRefusal(dir, Rgb, 2, JpegEncodeOptions(colour: jcYcck), jsBadColour)

    doAssertRaises IOError:
      discard writeJpeg(dir / "absent" / "file.jpg", Rgb, 2, 1)
    doAssertRaises IOError:
      discard writeJpeg(dir, Rgb, 2, 1)

    let path = dir / "readback.jpg"
    let pixels: array[18, byte] = default(array[18, byte])
    doAssert writeJpeg(path, pixels, 3, 2) == jsOk
    let picture = readJpeg(path)
    doAssert picture.status == jsOk, "could not read back the JPEG"
    doAssert picture.width == 3 and picture.height == 2, "wrong readback size"
    when defined(linux):
      checkShortWrite(dir / "short.jpg")
  finally:
    removeDir(dir)

when defined(linux):
  block fullDevice:
    if access("/dev/full", F_OK) == 0:
      doAssertRaises IOError:
        discard writeJpeg("/dev/full", Rgb, 2, 1)

  block closedDescriptors:
    let dir = createTempDir("jpegclosefd", "")
    try:
      let good = dir / "good.jpg"
      let beforeGood = descriptorEntries()
      doAssert writeJpeg(good, Rgb, 2, 1) == jsOk
      let afterGood = descriptorEntries()
      doAssert afterGood == beforeGood, "file stayed open after a good write"

      let bad = dir / "bad.jpg"
      shortenNextWrite = true
      let beforeBad = descriptorEntries()
      try:
        doAssertRaises IOError:
          discard writeJpeg(bad, Rgb, 2, 1)
      finally:
        shortenNextWrite = false
      let afterBad = descriptorEntries()
      doAssert afterBad == beforeBad, "file stayed open after a failed write"
    finally:
      removeDir(dir)
