## Checks the file boundary, byte limits and parity with the memory decoder.
## Seen to fail with the open/read skipped, the byte cap or EOF checks removed,
## the default options changed, or the decoder's status or pixels dropped;
## the empty `pixels` of a refused picture left as it was or only shortened to
## length 0; `close(file)` removed; a FIFO read with one `read` call per chunk.

import std/[assertions, os, strutils, tempfiles]
when defined(posix):
  from std/posix import access, mkfifo, F_OK
  import std/[osproc, streams]

import nimJPEGio

const
  Data = currentSourcePath().parentDir / "data"
  Grey = Data / "jpeg" / "grey_7x5_q75.jpg"
  Cmyk = Data / "jpeg" / "cmyk_32x24_q90.jpg"
  Progressive = Data / "jpeg" / "enc_prog_bands_420_96x40.jpg"
  Deep = Data / "jpeg" / "enc_prog_deep_scans_8x8.jpg"
  Camera = Data / "meta" / "camera.jpg"
  Rgb = JpegOptions(output: joRgb)

proc checkDecode(
    picture: JpegPicture, source: string, opts: JpegOptions, label: string
) =
  let header = peekJpeg(source.toOpenArrayByte(0, source.high), opts)
  var pixels = newSeq[byte](outputSize(header.info, opts))
  let decoded = decodeJpeg(source.toOpenArrayByte(0, source.high), pixels, opts)
  pixels.setLen(decoded.written)
  doAssert picture.status == decoded.status, label & " decode status"
  doAssert picture.info == decoded.info, label & " stored metadata"
  doAssert picture.orientation == decoded.info.orientation,
    label & " stored orientation"
  doAssert picture.pixels == pixels, label & " decoded pixels"
  if decoded.written > 0:
    let (w, h) =
      (outputWidth(decoded.info, opts.scale), outputHeight(decoded.info, opts.scale))
    doAssert (picture.width, picture.height) == (w, h), label & " output dimensions"
    doAssert picture.channels == outputChannels(decoded.info, opts.output),
      label & " output channels"
  else:
    doAssert (picture.width, picture.height, picture.channels) == (0, 0, 0),
      label & " empty output dimensions"

when defined(posix):
  const Feeder = "feed"

  proc feed(source, fifo: string) =
    ## Writes `source` into `fifo` a few bytes at a time, pausing so that the
    ## reader meets a partly filled pipe.
    let pipe = newFileStream(fifo, fmWrite)
    let data = readFile(source)
    for start in countup(0, data.high, 97):
      pipe.write(data[start .. min(start + 96, data.high)])
      pipe.flush()
      sleep(1)
    pipe.close()

  proc checkPipe(dir: string) =
    let fifo = dir / "fifo.jpg"
    doAssert mkfifo(fifo.cstring, 0o600) == 0, "mkfifo"
    # a child process can be stopped if the reader never takes all it writes
    let child = startProcess(
      getAppFilename(), args = [Feeder, Camera, fifo], options = {poParentStreams}
    )
    try:
      doAssert readJpeg(fifo) == readJpeg(Camera), "a pipe in small pieces"
      doAssert child.waitForExit(10_000) == 0, "the pipe's writer failed"
    finally:
      if child.running:
        child.terminate()
      discard child.waitForExit()
      child.close()

when defined(posix):
  if paramCount() == 3 and paramStr(1) == Feeder:
    feed(paramStr(2), paramStr(3))
    quit()

block fixtures:
  let cameraPicture = readJpeg(Camera)
  checkDecode(cameraPicture, readFile(Camera), Rgb, "camera")
  doAssert cameraPicture.orientation == 6, "camera orientation remains stored"
  doAssert (cameraPicture.width, cameraPicture.height) == (24, 16),
    "stored camera dimensions"
  let turned = upright(cameraPicture)
  doAssert (turned.width, turned.height) == (16, 24), "upright camera dimensions"
  doAssert turned.orientation == 1 and upright(turned) == turned,
    "upright camera orientation"

  let half = JpegOptions(scale: jscHalf)
  let grey = readJpeg(Grey, half)
  checkDecode(grey, readFile(Grey), half, "half grey")
  doAssert grey.channels == 1, "explicit scale keeps the options' stored output"

  let rgba = JpegOptions(output: joRgba)
  checkDecode(readJpeg(Cmyk, rgba), readFile(Cmyk), rgba, "CMYK to RGBA")

proc greyWithoutTable(side: int): string =
  ## The grey fixture claiming `side` by `side` pixels, its first Huffman table
  ## turned into a comment.
  result = readFile(Grey)
  let
    frame = result.find("\xFF\xC0")
    table = result.find("\xFF\xC4")
  doAssert frame >= 0 and table >= 0, "grey fixture markers"
  for field in [frame + 5, frame + 7]: # height, then width
    result[field] = char(side shr 8)
    result[field + 1] = char(side and 0xFF)
  result[table + 1] = '\xFE'

proc checkRefusedPixels(dir: string) =
  let path = dir / "no_table.jpg"
  for side in [7, 4600]:
    writeFile(path, greyWithoutTable(side))
    let refused = readJpeg(path)
    doAssert refused.status == jsMissingTable, "missing table: " & $refused.status
    doAssert (refused.info.width, refused.info.height) == (side, side), "claimed size"
    doAssert refused.pixels.len == 0 and refused.width == 0, "no pixels"
    doAssert refused.pixels.capacity == 0,
      "a refused picture keeps " & $refused.pixels.capacity & " bytes"

when defined(linux):
  proc openHandles(): int =
    for _ in walkDir("/proc/self/fd"):
      inc result

  proc checkHandles() =
    let before = openHandles()
    doAssert readJpeg(Grey).status == jsOk, "sound read"
    doAssert openHandles() == before, "a sound read leaves a file open"
    doAssert readJpeg(Grey, maxBytes = 1).status == jsTooLarge, "too large read"
    doAssert openHandles() == before, "a too large read leaves a file open"
    # opens, then fails on the first read: nothing is mapped at address 0
    doAssertRaises IOError:
      discard readJpeg("/proc/self/mem")
    doAssert openHandles() == before, "a failed read leaves a file open"

proc checkFiles(dir: string) =
  doAssertRaises IOError:
    discard readJpeg(dir / "missing.jpg")
  doAssertRaises IOError:
    discard readJpeg(dir)

  let path = dir / "picture.jpg"
  writeFile(path, "")
  let empty = readJpeg(path, maxBytes = 0)
  doAssert empty.status == jsNotJpeg and empty.pixels.len == 0,
    "empty file at zero limit"
  doAssert readJpeg(path, maxBytes = -1).status == jsTooLarge, "negative byte limit"

  writeFile(path, "not a JPEG")
  let invalid = readJpeg(path)
  doAssert invalid.status == jsNotJpeg and invalid.pixels.len == 0, "non-JPEG file"

  let source = readFile(Progressive)
  let cut = source[0 ..< source.len - 5]
  writeFile(path, cut)
  let damaged = readJpeg(path)
  doAssert damaged.status == jsTruncated and damaged.pixels.len > 0,
    "cut scan keeps pixels: " & $damaged.status & ", " & $damaged.pixels.len & " bytes"
  checkDecode(damaged, cut, Rgb, "cut scan")

  let opts = JpegOptions(output: joRgb, maxSamples: 1)
  checkDecode(readJpeg(path, opts), cut, opts, "decode sample limit")
  doAssert readJpeg(path, opts).status == jsTooLarge, "decode sample limit"

  let
    deep = readFile(Deep)
    manyScans = JpegOptions(output: joRgb, maxScans: 900)
  writeFile(path, deep)
  checkDecode(
    readJpeg(path, manyScans, maxBytes = deep.len),
    deep,
    manyScans,
    "file at the byte limit",
  )
  checkDecode(
    readJpeg(path, manyScans, maxBytes = high(int)),
    deep,
    manyScans,
    "largest byte limit",
  )
  let tooLarge = readJpeg(path, manyScans, maxBytes = deep.len - 1)
  doAssert tooLarge.status == jsTooLarge and tooLarge.pixels.len == 0,
    "one byte over the limit"
  doAssert readJpeg(path, maxBytes = 0).status == jsTooLarge,
    "nonempty file at zero limit"

proc checkAll() =
  let dir = createTempDir("jpegfiles", "")
  try:
    checkFiles(dir)
    checkRefusedPixels(dir)
    when defined(posix):
      checkPipe(dir)
    when defined(linux):
      checkHandles()
  finally:
    removeDir(dir)

block fileOutcomes:
  checkAll()

when defined(posix):
  block endlessDevice:
    if access("/dev/zero", F_OK) == 0:
      let endless = readJpeg("/dev/zero", maxBytes = 8193)
      doAssert endless.status == jsTooLarge and endless.pixels.len == 0,
        "endless device byte limit"
