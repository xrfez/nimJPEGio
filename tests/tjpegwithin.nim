## Checks the four byte-limited calls against ordinary JPEG output and a
## quality-by-quality reference. Also checks trials, workspace and file targets.
## Seen to fail with the quality and size checks bypassed, a search continued
## past a terminal trial, a fitting buffer overwritten, or fresh workspace or
## output buffers per trial. Omitting the kept profile, ignoring encoder errors
## or writing files after a refusal also failed.

import std/[assertions, os, tempfiles]
when defined(posix):
  import std/posix
when defined(linux):
  import ./utils/linuxcaps
import nimJPEGio
import nimJPEGio/within {.all.}

const
  Prefix = [0xAA'u8, 0xBB, 0xCC]
  Layouts = [
    (jlGrey, joStored, 1),
    (jlGrey, joGrey, 1),
    (jlRgb, joRgb, 3),
    (jlRgba, joRgba, 4),
    (jlBgr, joBgr, 3),
    (jlBgra, joBgra, 4),
    (jlCmyk, joCmyk, 4),
  ]

func sample(width, height, channels, seed: int): seq[byte] =
  result = newSeq[byte](width * height * channels)
  var noise = uint32(seed)
  for y in 0 ..< height:
    for x in 0 ..< width:
      for c in 0 ..< channels:
        noise = noise * 1664525'u32 + 1013904223'u32
        result[(y * width + x) * channels + c] =
          if (x + seed) mod 13 < 6:
            byte((x * 3 + y * 2 + c * 19) and 255)
          else:
            byte(noise shr 24)

proc reference(picture: JpegPicture, opts: JpegEncodeOptions, quality: int): seq[byte] =
  var used = opts
  used.quality = quality
  result = @[]
  doAssert encodeJpeg(picture, result, used) == jsOk

proc refused(written: JpegWritten, status: JpegStatus) =
  doAssert written == JpegWritten(status: status) and not written.ok,
    "expected " & $status & ", got " & $written

proc layoutsAndFiles(dir: string) =
  let path = dir / "layout.jpg"
  for (layout, output, channels) in Layouts:
    let
      pixels = sample(19, 23, channels, 13)
      picture = JpegPicture(
        width: 19,
        height: 23,
        output: output,
        channels: channels,
        pixels: pixels,
        inverted: output == joCmyk,
      )
    for progressive in [false, true]:
      for alpha in JpegAlpha:
        var opts = JpegEncodeOptions(
          layout: layout,
          quality: 91,
          progressive: progressive,
          alpha: alpha,
          background: [11'u8, 41, 89],
        )
        if layout == jlCmyk:
          opts.colour = jcYcck
        doAssert addComment(opts.segments, [4'u8, 5, 6]) == jsOk
        for fromPicture in [false, true]:
          var ordinary, floor: seq[byte] = @[]
          var lowOpts = opts
          lowOpts.quality = 35
          if fromPicture:
            ordinary = reference(picture, opts, opts.quality)
            floor = reference(picture, opts, lowOpts.quality)
          else:
            doAssert encodeJpeg(pixels, 19, 23, ordinary, opts) == jsOk
            doAssert encodeJpeg(pixels, 19, 23, floor, lowOpts) == jsOk
          doAssert ordinary.len > floor.len
          for limit in [ordinary.len, floor.len]:
            var dst = @Prefix
            writeFile(path, "old file")
            let memory =
              if fromPicture:
                encodeJpegWithin(picture, dst, limit, 35, opts)
              else:
                encodeJpegWithin(pixels, 19, 23, dst, limit, 35, opts)
            let written =
              if fromPicture:
                writeJpegWithin(path, picture, limit, 35, opts)
              else:
                writeJpegWithin(path, pixels, 19, 23, limit, 35, opts)
            doAssert memory.ok and memory.quality in 35 .. 91 and memory.bytes <= limit,
              "reported quality or length differs: " & $memory & " at limit " & $limit
            var expected: seq[byte] = @[]
            if limit == ordinary.len:
              doAssert memory.quality == 91, "a fitting requested quality was skipped"
              expected = ordinary
            elif fromPicture:
              expected = reference(picture, opts, memory.quality)
            else:
              var used = opts
              used.quality = memory.quality
              doAssert encodeJpeg(pixels, 19, 23, expected, used) == jsOk
            doAssert dst == @Prefix & expected,
              "limited encode differs from ordinary bytes"
            doAssert memory.bytes == expected.len,
              "reported length differs from the JPEG"
            doAssert written == memory and readFile(path) == cast[string](expected),
              "limited file differs from ordinary bytes"
          var dst = @Prefix
          writeFile(path, "kept file")
          if fromPicture:
            refused(encodeJpegWithin(picture, dst, floor.len - 1, 35, opts), jsTooLarge)
            refused(writeJpegWithin(path, picture, floor.len - 1, 35, opts), jsTooLarge)
          else:
            refused(
              encodeJpegWithin(pixels, 19, 23, dst, floor.len - 1, 35, opts), jsTooLarge
            )
            refused(
              writeJpegWithin(path, pixels, 19, 23, floor.len - 1, 35, opts), jsTooLarge
            )
          doAssert dst == @Prefix and readFile(path) == "kept file",
            "refusal changed output"

proc boundsAndRefusals(dir: string) =
  let
    missing = dir / "missing.jpg"
    path = dir / "quality.jpg"
    pixels = sample(23, 20, 3, 31)
    picture =
      JpegPicture(width: 23, height: 20, output: joRgb, channels: 3, pixels: pixels)
  var opts = JpegEncodeOptions(quality: 40)
  var dst = @Prefix
  for (start, floor, expected) in [
    (40, 60, 60), (120, 115, 100), (-2, -15, 1), (80, 130, 100)
  ]:
    opts.quality = start
    let jpeg = reference(picture, opts, expected)
    var got = @Prefix
    let written = encodeJpegWithin(picture, got, jpeg.len, floor, opts)
    doAssert written.ok and written.quality == expected and got == @Prefix & jpeg,
      "starting quality did not honor the clamped floor"
    got = @Prefix
    doAssert encodeJpegWithin(pixels, 23, 20, got, jpeg.len, floor, opts) == written
    doAssert got == @Prefix & jpeg
    doAssert writeJpegWithin(path, pixels, 23, 20, jpeg.len, floor, opts) == written
    doAssert readFile(path) == cast[string](jpeg)
    doAssert writeJpegWithin(path, picture, jpeg.len, floor, opts) == written
    doAssert readFile(path) == cast[string](jpeg)
    refused(encodeJpegWithin(picture, dst, jpeg.len - 1, floor, opts), jsTooLarge)
  opts.quality = 0
  refused(encodeJpegWithin([], 0, 0, dst, 0, 50, opts), jsBadQuality)
  refused(writeJpegWithin(missing, picture, -1, 50, opts), jsBadQuality)
  opts.quality = 40
  refused(encodeJpegWithin(picture, dst, -1, 0, opts), jsBadQuality)
  refused(writeJpegWithin(missing, [], 0, 0, -1, 0, opts), jsBadQuality)
  for limit in [0, -1]:
    refused(encodeJpegWithin([], 0, 0, dst, limit, 40, opts), jsTooLarge)
    refused(writeJpegWithin(missing, picture, limit, 40, opts), jsTooLarge)
  refused(encodeJpegWithin([], 23, 20, dst, 1_000_000, 40, opts), jsBufferSize)
  refused(writeJpegWithin(missing, [], 23, 20, 1_000_000, 40, opts), jsBufferSize)
  var invalid = picture
  invalid.channels = 4
  refused(encodeJpegWithin(invalid, dst, 1_000_000, 40, opts), jsBadSize)
  refused(writeJpegWithin(missing, invalid, 1_000_000, 40, opts), jsBadSize)
  opts.segments = @[1'u8]
  refused(encodeJpegWithin(pixels, 23, 20, dst, 1, 40, opts), jsTooLarge)
  refused(writeJpegWithin(missing, picture, 1, 40, opts), jsTooLarge)
  refused(encodeJpegWithin(pixels, 23, 20, dst, 1000, 40, opts), jsBadMetadata)
  doAssert dst == @Prefix and not fileExists(missing), "refusal created output"

  var alias = pixels
  let jpeg = reference(picture, JpegEncodeOptions(), 75)
  doAssert encodeJpegWithin(
    alias.toOpenArray(0, alias.high), 23, 20, alias, jpeg.len, 40
  ).ok
  doAssert alias == pixels & jpeg, "pixel view changed before it was read"

proc profileAndTables(dir: string) =
  let path = dir / "icc.jpg"
  var picture = JpegPicture(
    width: 29,
    height: 20,
    output: joRgb,
    channels: 3,
    pixels: sample(29, 20, 3, 23),
    profile: newSeq[byte](70_000),
  )
  for i, c in "RGB ":
    picture.profile[16 + i] = byte(c)
  picture.profile[^1] = 98
  var opts = JpegEncodeOptions(quality: 90)
  let floor = reference(picture, opts, 40)
  var dst = @Prefix
  # Bad geometry shows whether the profile alone stops the search before encoding.
  var invalid = picture
  invalid.width = 0
  refused(encodeJpegWithin(invalid, dst, 70_036, 40, opts), jsTooLarge)
  refused(encodeJpegWithin(picture, dst, floor.len - 1, 40, opts), jsTooLarge)
  refused(writeJpegWithin(path, picture, floor.len - 1, 40, opts), jsTooLarge)
  doAssert dst == @Prefix and not fileExists(path), "oversize ICC was dropped"
  let written = writeJpegWithin(path, picture, floor.len, 40, opts)
  doAssert written.ok and written.quality >= 40 and written.bytes <= floor.len
  let expected = reference(picture, opts, written.quality)
  let got = readJpeg(path)
  doAssert got.ok and got.profile == picture.profile, "profile changed"
  doAssert encodeJpegWithin(picture, dst, expected.len, 40, opts) == written
  doAssert dst == @Prefix & expected

  opts.sharedTables = true
  refused(encodeJpegWithin(picture, dst, expected.len, 40, opts), jsBadMetadata)
  refused(writeJpegWithin(path, picture, expected.len, 40, opts), jsBadMetadata)
  doAssert dst == @Prefix & expected and readFile(path) == cast[string](expected),
    "shared tables dropped a kept profile"
  picture.profile = @[]
  for progressive in [false, true]:
    opts.progressive = progressive
    opts.quality = 90
    let limit = reference(picture, opts, 55).len
    for fromPicture in [false, true]:
      dst.setLen(0)
      let written =
        if fromPicture:
          encodeJpegWithin(picture, dst, limit, 35, opts)
        else:
          encodeJpegWithin(picture.pixels, 29, 20, dst, limit, 35, opts)
      let file =
        if fromPicture:
          writeJpegWithin(path, picture, limit, 35, opts)
        else:
          writeJpegWithin(path, picture.pixels, 29, 20, limit, 35, opts)
      doAssert written.ok and written == file and written.quality < opts.quality
      doAssert dst == reference(picture, opts, written.quality)
      doAssert readFile(path) == cast[string](dst)
      var tablesBytes: seq[byte] = @[]
      var used = opts
      used.quality = written.quality
      doAssert writeJpegTables(used, tablesBytes) == jsOk
      var tables: JpegTables
      doAssert readJpegTables(tablesBytes, tables) == jsOk
      var decoded = newSeq[byte](picture.pixels.len)
      let status = decodeJpeg(dst, tables, decoded)
      used.sharedTables = false
      let full = decodeJpeg(reference(picture, used, written.quality))
      doAssert status.ok and full.ok and decoded == full.pixels,
        "returned quality does not reproduce the shared tables"

proc fileTargets(dir: string) =
  let
    path = dir / "target.jpg"
    pixels = [13'u8, 85, 192]
    picture =
      JpegPicture(width: 1, height: 1, output: joRgb, channels: 3, pixels: @pixels)
    expected = cast[string](reference(picture, JpegEncodeOptions(), 75))
  for fromPicture in [false, true]:
    template writeLimited(path: string, limit: int): JpegWritten =
      if fromPicture:
        writeJpegWithin(path, picture, limit, 75)
      else:
        writeJpegWithin(path, pixels, 1, 1, limit, 75)

    when defined(posix):
      let
        original = dir / "original.jpg"
        link = dir / "link.jpg"
      writeFile(path, "old")
      createHardlink(path, original)
      createSymlink("target.jpg", link)
      doAssert writeLimited(link, expected.len).ok
      doAssert symlinkExists(link) and readFile(path) == expected and
        readFile(original) == "old",
        "limited file write did not replace the target atomically"
      removeFile(link)
      removeFile(original)

    writeFile(path, "read-only")
    let permissions = getFilePermissions(path)
    setFilePermissions(path, {fpUserRead, fpGroupRead, fpOthersRead})
    when defined(linux):
      let hadOverride = setOverride(false)
    try:
      refused(writeLimited(path, expected.len - 1), jsTooLarge)
      when defined(linux) or defined(windows):
        doAssertRaises IOError:
          discard writeLimited(path, expected.len)
      else:
        if not isAdmin():
          doAssertRaises IOError:
            discard writeLimited(path, expected.len)
      doAssert readFile(path) == "read-only"
    finally:
      when defined(linux):
        discard setOverride(hadOverride)
      setFilePermissions(path, permissions)

    when defined(posix):
      let pipe = dir / "fifo.jpg"
      doAssert mkfifo(pipe.cstring, Mode(0o600)) == 0
      # A refusal without a reader must return without opening the FIFO.
      refused(writeLimited(pipe, expected.len - 1), jsTooLarge)
      let reader = posix.open(pipe.cstring, O_RDONLY or O_NONBLOCK)
      doAssert reader >= 0
      try:
        doAssert writeLimited(pipe, expected.len).ok
        var info: Stat
        doAssert lstat(pipe.cstring, info) == 0 and S_ISFIFO(info.st_mode),
          "FIFO was replaced"
        var received = newString(expected.len)
        doAssert posix.read(reader, addr received[0], received.len) == received.len
        doAssert received == expected, "FIFO got other bytes"
      finally:
        discard posix.close(reader)
        removeFile(pipe)

proc sweep() =
  for i in 0 ..< 52:
    let
      width = 9 + i mod 18
      height = 7 + i mod 13
      (layout, output, channels) = Layouts[i mod Layouts.len]
      picture = JpegPicture(
        width: width,
        height: height,
        output: output,
        channels: channels,
        pixels: sample(width, height, channels, i),
      )
      opts = JpegEncodeOptions(layout: layout, quality: 100, progressive: i mod 2 == 0)
      floor = 1 + i mod 43
    var sizes: array[101, int]
    for quality in floor .. 100:
      sizes[quality] = reference(picture, opts, quality).len
    for limit in [
      sizes[floor] - 1,
      sizes[floor],
      sizes[100],
      sizes[72],
      sizes[88],
      (sizes[100] + sizes[floor]) div 2,
    ]:
      var dst = @Prefix
      let written = encodeJpegWithin(picture, dst, limit, floor, opts)
      if sizes[floor] > limit and sizes[100] > limit:
        refused(written, jsTooLarge)
        doAssert dst == @Prefix
      else:
        doAssert written.ok and written.quality in floor .. 100,
          "fit or quality floor violated"
        doAssert written.bytes == sizes[written.quality] and written.bytes <= limit,
          "byte cap exceeded"
        doAssert dst == @Prefix & reference(picture, opts, written.quality),
          "winning bytes lost"
        if sizes[100] <= limit:
          doAssert written.quality == 100, "a fitting requested quality was skipped"

proc resources() =
  for first in 1 .. 100:
    for floor in 1 .. first:
      for highest in (floor - 1) .. first:
        var
          fits: bool
          count: int
          best: int
        for quality in trialQualities(first, floor, fits):
          inc count
          doAssert count <= 9, "more than nine encodes"
          fits = quality <= highest
          if fits:
            best = quality
        let expected = if highest < floor: 0 else: highest
        doAssert best == expected, "search missed the fitting interval"
        if highest == first or first == floor:
          doAssert count == 1, "single-quality search repeated an encode"
        elif highest < floor:
          doAssert count == 2, "search continued after the floor was refused"

  when defined(nimAllocStats):
    let
      pixels = sample(197, 174, 3, 37)
      opts = JpegEncodeOptions(quality: 100, huffman: jhStandard)
    var first, dst: seq[byte] = @[]
    let beforeOne = getAllocStats()
    doAssert encodeJpeg(pixels, 197, 174, first, opts) == jsOk
    let one = cast[tuple[allocs, deallocs: int]](getAllocStats() - beforeOne).allocs
    let before = getAllocStats()
    let written = encodeJpegWithin(pixels, 197, 174, dst, first.len div 2, 1, opts)
    let search = cast[tuple[allocs, deallocs: int]](getAllocStats() - before).allocs
    doAssert written.ok and written.quality in 30 .. 95
    # Standard Huffman tables avoid allocations for a temporary tree on each trial.
    doAssert search <= one + 4,
      "workspace or output was reallocated per trial: " & $search & " vs. " & $one

let dir = createTempDir("tjpegwithin", "")
try:
  boundsAndRefusals(dir)
  layoutsAndFiles(dir)
  profileAndTables(dir)
  fileTargets(dir)
  sweep()
  resources()
finally:
  removeDir(dir)
