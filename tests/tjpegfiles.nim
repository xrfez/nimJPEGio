## Checks the file boundary, byte limits and parity with the memory decoder.
## Seen to fail with the open/read skipped, the byte cap or EOF checks removed,
## `JpegOptions.output` defaulting to `joStored`, `readJpeg` with a default output
## of its own, `JpegOptions.maxSamples` defaulting to 2^29, or the decoder's status
## or pixels dropped;
## the empty `pixels` of a refused picture left as it was or only shortened to
## length 0; `close(file)` removed; a FIFO read with one `read` call per chunk.
## A sound peek, a peek over the byte limit and a failed peek left a file open
## with `close(file)` taken out of `readJpegHeaders`.
## The original Huffman check refused the grey fixture with its DHT removed.
## The FIFO test hung with an immediate child exit when the reader was in the
## parent. Blocking I/O, no deadline, no writer close and no forced kill each
## caused a stall. With SIGPIPE protection removed and runtime signal handling
## disabled, an interrupted write killed the parent. Seeking before reading
## the header made the file peek fail on a FIFO.

import std/[assertions, os, strutils, tempfiles]
when defined(posix):
  import std/[monotimes, osproc, times]
  from std/posix import
    access, close, mkfifo, open, signal, write, EAGAIN, EINTR, ENXIO, F_OK, O_NONBLOCK,
    O_WRONLY, SIG_IGN, SIGPIPE

import nimJPEGio

const
  Data = currentSourcePath().parentDir / "data"
  Grey = Data / "jpeg" / "grey_7x5_q75.jpg"
  Cmyk = Data / "jpeg" / "cmyk_32x24_q90.jpg"
  Ycck = Data / "jpeg" / "ycck_32x24_q90.jpg"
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
  const
    PipeReader = "pipe-reader"
    PipePeeker = "pipe-peeker"

  proc pausePipe(deadline: MonoTime, stage: string) =
    if getMonoTime() >= deadline:
      raise newException(IOError, "JPEG pipe timed out " & stage)
    sleep(1)

  proc openPipe(fifo: string, child: Process, deadline: MonoTime): cint =
    while true:
      let fd = open(fifo.cstring, O_WRONLY or O_NONBLOCK)
      if fd >= 0:
        return fd
      let err = osLastError()
      if err notin [OSErrorCode(ENXIO), OSErrorCode(EINTR)]:
        raiseOSError(err, "opening the JPEG pipe")
      let code = child.peekExitCode()
      if code != -1:
        raise newException(IOError, "JPEG pipe reader exited before opening: " & $code)
      pausePipe(deadline, "opening the writer")

  proc writePipe(fd: cint, data: string, deadline: MonoTime) =
    var offset = 0
    while offset < data.len:
      # Feed small pieces so the reader has to handle a partly filled pipe.
      let count = write(fd, addr data[offset], min(97, data.len - offset))
      if count > 0:
        offset += count
      else:
        let err = osLastError()
        if err notin [OSErrorCode(EAGAIN), OSErrorCode(EINTR)]:
          raiseOSError(err, "writing to the JPEG pipe")
      pausePipe(deadline, "writing")

  proc checkPipe(dir, mode: string) =
    let fifo = dir / (mode & ".jpg")
    if mkfifo(fifo.cstring, 0o600) != 0:
      raiseOSError(osLastError(), "creating the JPEG pipe")
    let data = readFile(Camera)
    let deadline = getMonoTime() + initDuration(seconds = 10)
    let child =
      startProcess(getAppFilename(), args = [mode, fifo], options = {poParentStreams})
    # A reader that exits mid-write must report EPIPE so cleanup can run.
    signal(SIGPIPE, SIG_IGN)
    try:
      let fd = openPipe(fifo, child, deadline)
      try:
        writePipe(fd, data, deadline)
      finally:
        discard close(fd) # EOF lets the child finish reading.
      while child.running:
        pausePipe(deadline, "waiting for the reader")
      let code = child.peekExitCode()
      if code != 0:
        raise newException(IOError, "JPEG pipe reader failed: " & $code)
    finally:
      if child.running:
        child.kill()
      discard child.waitForExit()
      child.close()

  if paramCount() == 2 and paramStr(1) == PipeReader:
    doAssert readJpeg(paramStr(2)) == readJpeg(Camera), "a pipe in small pieces"
    quit()
  if paramCount() == 2 and paramStr(1) == PipePeeker:
    doAssert peekJpegFile(paramStr(2)) == peekJpeg(readFile(Camera)),
      "peek at a pipe in small pieces"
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

  let half = JpegOptions(output: joStored, scale: jscHalf)
  let grey = readJpeg(Grey, half)
  checkDecode(grey, readFile(Grey), half, "half grey")
  doAssert grey.channels == 1, "stored output at half size"

  let rgba = JpegOptions(output: joRgba)
  checkDecode(readJpeg(Cmyk, rgba), readFile(Cmyk), rgba, "CMYK to RGBA")

proc checkDefaultRgb(path: string, components: int) =
  ## Every call gives RGB when the options say nothing of the output.
  let
    source = readFile(path)
    data = @(source.toOpenArrayByte(0, source.high))
    plain = readJpeg(path)
    limited = JpegOptions(maxScans: 90)
    size = outputSize(plain.info, limited)
  doAssert plain.status == jsOk and plain.info.components == components, path
  doAssert readJpeg(path, limited) == plain, "one option changes the output: " & path
  doAssert plain == readJpeg(path, Rgb) and plain.channels == 3, "not RGB: " & path
  doAssert size == plain.pixels.len, "the size is not that of RGB: " & path
  doAssert peekJpeg(data).ok and peekJpeg(data, limited).ok, "peek: " & path

  let tables = JpegTables()
  var
    dec: JpegDecoder
    pixels = newSeq[byte](size)
  template check(call: JpegResult) =
    pixels = newSeq[byte](size)
    doAssert call.ok and pixels == plain.pixels, "decodeJpeg is not RGB: " & path

  check decodeJpeg(data, pixels)
  check decodeJpeg(data, tables, pixels)
  check decodeJpeg(dec, data, pixels)
  check decodeJpeg(dec, data, tables, pixels)
  check decodeJpeg(data, pixels, limited)
  check decodeJpeg(data, tables, pixels, limited)
  check decodeJpeg(dec, data, pixels, limited)
  check decodeJpeg(dec, data, tables, pixels, limited)

  let stored = readJpeg(path, JpegOptions(output: joStored))
  doAssert stored.status == jsOk and stored.channels == components and
    stored.pixels != plain.pixels, "stored samples on request: " & path

block rgbWithoutAsking:
  for (path, components) in [(Grey, 1), (Camera, 3), (Cmyk, 4), (Ycck, 4)]:
    checkDefaultRgb(path, components)

proc greyWithoutQuant(side: int): string =
  ## The grey fixture claiming `side` by `side` pixels, with its DQT turned into a comment.
  result = readFile(Grey)
  let
    frame = result.find("\xFF\xC0")
    table = result.find("\xFF\xDB")
  doAssert frame >= 0 and table >= 0, "grey fixture markers"
  for field in [frame + 5, frame + 7]: # height, then width
    result[field] = char(side shr 8)
    result[field + 1] = char(side and 0xFF)
  result[table + 1] = '\xFE'

proc checkRefusedPixels(dir: string) =
  let path = dir / "no_table.jpg"
  # 3 * 9460 * 9460 is just over the 2^28 samples of the default limit.
  writeFile(path, greyWithoutQuant(9460))
  let large = readJpeg(path)
  doAssert large.status == jsTooLarge and large.pixels.capacity == 0,
    "over the default sample limit: " & $large.status
  for side in [7, 4600]:
    writeFile(path, greyWithoutQuant(side))
    let refused = readJpeg(path)
    doAssert refused.status == jsMissingTable, "missing table: " & $refused.status
    doAssert (refused.info.width, refused.info.height) == (side, side), "claimed size"
    doAssert refused.pixels.len == 0 and refused.width == 0, "no pixels"
    doAssert refused.pixels.capacity == 0,
      "a refused picture keeps " & $refused.pixels.capacity & " bytes"

proc checkStandardHuffman(dir: string) =
  let
    path = dir / "no_dht.jpg"
    source = readFile(Grey)
  var bare = source
  var at = bare.find("\xFF\xC4")
  doAssert at >= 0
  while at >= 0:
    bare[at + 1] = '\xFE'
    at = bare.find("\xFF\xC4", at + 2)
  writeFile(path, bare)
  let decoded = readJpeg(path)
  doAssert decoded.status == jsOk and decoded == readJpeg(Grey),
    "file with no DHT got " & $decoded.status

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
    doAssert peekJpegFile(Grey).status == jsOk, "sound peek"
    doAssert openHandles() == before, "a sound peek leaves a file open"
    # Two bytes are only the SOI, so the header is not settled within the limit.
    doAssert peekJpegFile(Grey, maxBytes = 2).status == jsTooLarge, "too large peek"
    doAssert openHandles() == before, "a too large peek leaves a file open"
    doAssertRaises IOError:
      discard peekJpegFile("/proc/self/mem")
    doAssert openHandles() == before, "a failed peek leaves a file open"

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
    checkStandardHuffman(dir)
    checkRefusedPixels(dir)
    when defined(posix):
      checkPipe(dir, PipeReader)
      checkPipe(dir, PipePeeker)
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
