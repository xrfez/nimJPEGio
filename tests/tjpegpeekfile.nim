## Checks path and byte peeks against the same fixtures and cut headers.
## Seen to fail with whole-file and buffered reads, either byte cap removed,
## EOF or EOI treated as provisional, truncated segments or unfinished format
## signatures treated as final, and read errors without the path.
import std/[assertions, os, strutils, tempfiles]
import nimJPEGio
import utils/jpegread

when defined(linux):
  from std/posix import close, lseek, SEEK_CUR
  import utils/linuxcaps

  {.passL: "-Wl,--wrap=fread".}

  var
    countReads = false
    failRead = false
    bytesRead, fileOffset: int

  proc realRead(
    dst: pointer, size, count: csize_t, file: File
  ): csize_t {.importc: "__real_fread", cdecl, raises: [].}

  proc countRead(
      dst: pointer, size, count: csize_t, file: File
  ): csize_t {.exportc: "__wrap_fread", cdecl, raises: [].} =
    if failRead:
      failRead = false
      discard close(getFileHandle(file))
    result = realRead(dst, size, count, file)
    if countReads:
      bytesRead += int(size * result)
      fileOffset = int(lseek(getFileHandle(file), 0, SEEK_CUR))

const
  Chunk = 64 * 1024
  Data = currentSourcePath().parentDir / "data"

proc put(path: string, data: openArray[byte]) =
  let file = open(path, fmWrite)
  defer:
    close(file)
  doAssert writeBytes(file, data, 0, data.len) == data.len

proc check(path, label: string, data: openArray[byte], opts = JpegOptions()) =
  put(path, data)
  doAssert peekJpegFile(path, opts) == peekJpeg(data, opts), label

proc readWithin(
    path: string,
    expected: JpegResult,
    count: int,
    label: string,
    maxBytes = 1 shl 28,
    opts = JpegOptions(),
) =
  when defined(linux):
    bytesRead = 0
    fileOffset = 0
    countReads = true
  let got = peekJpegFile(path, opts, maxBytes)
  when defined(linux):
    countReads = false
  doAssert got.status == expected.status,
    label & ": got " & $got.status & ", expected " & $expected.status
  doAssert got == expected, label & ": header information or counts differ"
  when defined(linux):
    doAssert bytesRead == count and fileOffset == count,
      label & ": read " & $bytesRead & " bytes, file offset " & $fileOffset &
        ", expected " & $count

proc padded(data: openArray[byte], insertAt, size: int): seq[byte] =
  result = data[0 ..< insertAt]
  var left = size
  while left > 0:
    let n = min(left, 60 * 1024)
    doAssert n >= 4
    let len = n - 2
    result.add [0xFF'u8, 0xEF, byte(len shr 8), byte(len and 255)]
    result.setLen(result.len + n - 4)
    left -= n
  result.add data[insertAt .. data.high]

proc checkFixtures(path: string) =
  for name in walkDirRec(Data):
    if name.endsWith(".jpg"):
      let
        data = jpegread.readBytes(name)
        label = name.extractFilename
        spans = segments(data)
      doAssert spans.len > 0 and spans[^1][0] == 0xDA, label
      var frame = 0
      for (marker, start, _) in spans:
        if marker in {0xC0, 0xC1, 0xC2}:
          frame = start
          break
      doAssert frame > 2, label
      check(path, label, data)
      let scan = spans[^1][1]
      for (boundary, at, where) in [
        (Chunk, frame - 100, "APP payload"),
        (Chunk, frame, "between segments"),
        (Chunk, frame + 1, "between marker bytes"),
        (Chunk, frame + 3, "in segment length"),
        (Chunk, scan + 5, "in scan header"),
        (2 * Chunk, scan + 5, "in scan header at 128 KiB"),
        (2 * Chunk, frame - 60_000, "after about 190 KiB of APP"),
      ]:
        check(path, label & " " & where, padded(data, frame, boundary - at))

proc checkHeaders(path: string, grey: seq[byte]) =
  let
    camera = jpegread.readBytes(Data / "meta" / "camera.jpg")
    exif = headerSegment(camera, 0xE1)
    (_, scan, scanEnd) = segments(grey)[^1]
    tail = newSeq[byte](3 * Chunk)
    tooLarge = JpegResult(status: jsTooLarge)
  doAssert exif.len > 10
  let largeExif =
    @[0xFF'u8, 0xD8, 0xFF, 0xE1, 0xEA, 0x60] & exif[4 .. ^1] &
    newSeq[byte](60_000 - 2 - (exif.len - 4)) & grey[2 .. ^1]
  doAssert peekJpeg(largeExif).info.orientation == 6, "large EXIF orientation"
  put(path, largeExif & tail)
  readWithin(path, peekJpeg(largeExif), Chunk, "large EXIF")

  var icc: seq[byte] = @[]
  doAssert addIccProfile(icc, newSeq[byte](3 * 1024 * 1024)) == jsOk
  let largeIcc = grey[0 ..< scan] & icc & grey[scan .. ^1]
  doAssert peekJpeg(largeIcc).info.icc, "large ICC presence"
  put(path, largeIcc & newSeq[byte](2 * 1024 * 1024))
  readWithin(path, peekJpeg(largeIcc), 4 * 1024 * 1024, "large ICC")
  readWithin(path, tooLarge, 2 * 1024 * 1024, "ICC over byte limit", 2 * 1024 * 1024)

  put(path, grey & tail)
  readWithin(path, peekJpeg(grey), Chunk, "small headers")
  readWithin(path, peekJpeg(grey), scanEnd, "exact header byte limit", scanEnd)
  readWithin(path, tooLarge, scanEnd - 1, "cut scan at byte limit", scanEnd - 1)
  readWithin(path, tooLarge, 0, "zero byte limit", 0)
  readWithin(path, tooLarge, 0, "negative byte limit", -1)
  doAssert peekJpegFile(path & ".missing", maxBytes = -1) == tooLarge,
    "negative limit opened the path"
  let opts = JpegOptions(maxWidth: 1)
  readWithin(path, peekJpeg(grey, opts), Chunk, "frame limits", opts = opts)

  let (tables, _) = splitTables(grey)
  put(path, tables & tail)
  readWithin(path, peekJpeg(tables), Chunk, "tables-only EOI")
  for n in 0 ..< scanEnd:
    check(path, "header cut at " & $n, grey.toOpenArray(0, n - 1))
  let lateExif = padded(grey[0 ..< scan] & exif & grey[scan .. ^1], scan, Chunk - scan)
  put(path, lateExif & tail)
  doAssert peekJpeg(lateExif).info.orientation == 6, "EXIF after the first chunk"
  readWithin(
    path, peekJpeg(lateExif), 2 * Chunk, "first chunk ends after an accepted frame"
  )

  let badLength = @[0xFF'u8, 0xD8, 0xFF, 0xE1, 0, 1]
  put(path, badLength & tail)
  readWithin(path, peekJpeg(badLength), Chunk, "bad marker length")
  let badTable = @[0xFF'u8, 0xD8, 0xFF, 0xDB, 0, 3, 0xFF]
  doAssert peekJpeg(badTable).status == jsBadTable, "bad table fixture"
  put(path, badTable & grey[2 .. ^1] & tail)
  readWithin(
    path, peekJpeg(badTable & grey[2 .. ^1]), Chunk, "bad table before JPEG frame"
  )

proc checkFormats(path: string, grey: seq[byte]) =
  let
    png = "\x89PNG\r\n\x1A\n" & repeat('\0', 2 * Chunk)
    avif = "\0\0\0\x40ftypmif1" & repeat('\0', 48) & "avif" & repeat('\0', Chunk)
    ls = @[0xFF'u8, 0xD8, 0xFF, 0xF7, 0, 2]
    eoi = @[0xFF'u8, 0xD9]
    tooLarge = JpegResult(status: jsTooLarge)
  writeFile(path, png)
  readWithin(path, peekJpeg(png), Chunk, "PNG refusal")
  readWithin(path, peekJpeg(png), 8, "complete PNG signature", 8)
  readWithin(path, tooLarge, 7, "partial PNG signature", 7)
  for (data, limit) in [
    ("xyz12345", 8),
    ("RIFFabcdWEBP", 12),
    ("  <html>", 4),
    (repeat(' ', 19) & "<x", 20),
    ("\xEF\xBB\xBF <x>", 6),
  ]:
    writeFile(path, data)
    readWithin(path, peekJpeg(data), limit, "format at byte limit " & $limit, limit)

  doAssert peekJpeg(avif).info.format == jfAvif
  writeFile(path, avif)
  readWithin(path, peekJpeg(avif), Chunk, "AVIF compatible brand")
  readWithin(path, tooLarge, 63, "partial AVIF compatible brand", 63)
  writeFile(path, "GIF89a")
  readWithin(path, tooLarge, 2, "partial GIF signature", 2)
  writeFile(path, "RIFFftypWEBP")
  readWithin(path, tooLarge, 10, "partial WebP signature", 10)
  writeFile(path, "abcd<q")
  readWithin(path, peekJpeg("abcd<q"), 6, "unknown at EOF", 8)
  writeFile(path, "example   ")
  readWithin(path, peekJpeg("example   "), 7, "signature mismatch", 7)
  let
    markup = repeat(' ', 8) & "<x"
    lateBom = repeat(' ', 16) & "\xEF\xBB\xBF<x"
  writeFile(path, markup)
  readWithin(path, tooLarge, 9, "partial markup delimiter", 9)
  writeFile(path, lateBom)
  readWithin(path, peekJpeg(lateBom), 18, "BOM too late to introduce markup", 18)

  # A reserved marker cannot change SOF55's classification even if its payload is cut.
  let reserved = ls & @[0xFF'u8, 0x02, 0, 8] & newSeq[byte](6)
  put(path, reserved)
  readWithin(
    path,
    peekJpeg(reserved),
    reserved.len - 1,
    "JPEG-LS before a reserved marker",
    reserved.len - 1,
  )

  let lateLs = padded(ls & eoi, 2, Chunk + 100)
  doAssert peekJpeg(lateLs).info.format == jfJpegLs
  put(path, lateLs & newSeq[byte](2 * Chunk))
  readWithin(path, peekJpeg(lateLs), 2 * Chunk, "JPEG-LS beyond the first chunk")
  for pad in [Chunk - ls.len, Chunk + 100]:
    let jpegWithLs = padded(ls & grey[2 .. ^1], ls.len, pad)
    doAssert peekJpeg(jpegWithLs).info.format == jfJpeg
    put(path, jpegWithLs & newSeq[byte](2 * Chunk))
    readWithin(
      path, peekJpeg(jpegWithLs), 2 * Chunk, "JPEG frame after SOF55, pad " & $pad
    )
  let badTable = @[0xFF'u8, 0xD8, 0xFF, 0xDB, 0, 3, 0xFF]
  let refusedLs = padded(badTable & ls[2 .. ^1] & eoi, badTable.len, Chunk)
  doAssert peekJpeg(refusedLs).info.format == jfJpegLs
  put(path, refusedLs)
  readWithin(path, peekJpeg(refusedLs), refusedLs.len, "bad table before a late SOF55")

proc checkIo(path: string) =
  var message = ""
  try:
    discard peekJpegFile(path)
  except IOError as e:
    message = e.msg
  doAssert path in message, "IOError did not name " & path & ": " & message

proc checkPaths(dir: string) =
  let
    path = dir / "photo.jpg"
    grey = fixture("grey_7x5_q75")
  checkHeaders(path, grey)
  checkFixtures(path)
  checkFormats(path, grey)
  checkIo(dir / "missing.jpg")
  checkIo(dir)
  when defined(linux):
    failRead = true
    checkIo(path)
    doAssert not failRead, "the injected read error was reached"
    let
      hadOverride = setOverride(false)
      hadReadSearch = setReadSearch(false)
    try:
      setFilePermissions(path, {})
      checkIo(path)
    finally:
      discard setReadSearch(hadReadSearch)
      discard setOverride(hadOverride)
      setFilePermissions(path, {fpUserRead, fpUserWrite})
  elif defined(posix):
    if not isAdmin():
      setFilePermissions(path, {})
      checkIo(path)

let dir = createTempDir("jpegpeekfile", "")
try:
  checkPaths(dir)
finally:
  removeDir(dir)
