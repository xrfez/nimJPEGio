## Checks `encodeJpeg` and `writeJpeg` of a `JpegPicture` against the calls for
## a buffer of pixels, and by reading what they write.
## Seen to fail with each of these alone: the refusal of two to four stored
## components, the check of channels against `output`, `stride` not reset,
## `bottomUp` not reset, the layout check's status overwritten by the encoder's, no
## flip for inverted samples, and a file written after a refusal.
## The ink checks failed when the source marker supplied the pixel convention,
## the `joCmyk` check was removed, the encoder flipped unconditionally, or
## `upright` dropped the convention.
## Skipping the channel check gave jsBufferSize for a four-channel joBgr picture.
## The ICC checks failed when profile writes were omitted, a mismatched profile
## was written, the caller's ICC segments were followed by a second profile, or
## shared tables tried to carry ICC. They also failed when the header and size
## refusals were bypassed or a multi-chunk profile was cut or skipped on a second write.
## Keeping a source profile shorter than its header failed the round trip.
## Bypassing the ICC capacity check kept a profile that did not fit. Planning
## ICC after a refused base plan hid the capacity refusal.

import std/[assertions, os, sequtils, tempfiles]
import nimJPEGio
import nimJPEGio/bitwriter
import nimJPEGio/encoder {.all.}

const Data = currentSourcePath().parentDir / "data"

block profileOutputCapacity:
  let picture = readJpeg(Data / "meta" / "camera.jpg")
  doAssert picture.ok and picture.profile.len > 128
  var
    plan: EncodePlan
    opts = JpegEncodeOptions()
    icc: seq[byte] = @[]
  # Reserve the full output for the 24-by-16 source using a synthetic prefix.
  let padding = newSeq[byte](65_533)
  for i in 1 .. 4:
    doAssert addComment(opts.segments, padding) == jsOk
  doAssert addIccProfile(icc, picture.profile) == jsOk
  let
    callerSegments = opts.segments
    prefix = high(int) - (12 * BlockReserve + 2048) - callerSegments.len
  doAssert planPicture(picture, prefix + 1, opts, plan) == jsTooLarge,
    "ICC planning hid the refusal of an already full output"
  for room in [0, icc.len - 1]:
    doAssert planPicture(picture, prefix - room, opts, plan) == jsOk,
      "source ICC refused an otherwise writable picture"
    doAssert opts.segments == callerSegments, "source ICC exceeded output capacity"
  doAssert planPicture(picture, prefix - icc.len, opts, plan) == jsOk
  doAssert opts.segments == callerSegments & icc, "source ICC fit the output exactly"

proc inkPixels(picture: JpegPicture): seq[byte] =
  ## The samples as the call for a buffer takes them.
  result = picture.pixels
  if picture.inverted:
    result.applyIt(255'u8 - it)

proc layoutOf(picture: JpegPicture): JpegLayout =
  case picture.output
  of joStored, joGrey: jlGrey
  of joRgb: jlRgb
  of joRgba: jlRgba
  of joCmyk: jlCmyk
  of joBgr: jlBgr
  of joBgra: jlBgra

proc checkLongCall(source: JpegPicture, dir, label: string) =
  var picture = source
  picture.profile = @[] # Compare the pixel-only forms byte for byte.
  for quality in [-1, 90]: # -1: options left out
    var expected, got: seq[byte] = @[9'u8]
    var opts = JpegEncodeOptions(layout: picture.layoutOf)
    let path = dir / "short.jpg"
    if quality < 0:
      doAssert encodeJpeg(
        picture.inkPixels, picture.width, picture.height, expected, opts
      ) == jsOk, label
      doAssert encodeJpeg(picture, got) == jsOk, label
      doAssert writeJpeg(path, picture) == jsOk, label
    else:
      opts.quality = quality
      doAssert encodeJpeg(
        picture.inkPixels, picture.width, picture.height, expected, opts
      ) == jsOk, label
      # A layout, stride and row order that contradict the picture are not looked at.
      let short = JpegEncodeOptions(
        quality: quality, layout: jlCmyk, stride: 100_000, bottomUp: true
      )
      doAssert encodeJpeg(picture, got, short) == jsOk, label
      doAssert writeJpeg(path, picture, short) == jsOk, label
    doAssert got == expected, label & " differs from the long call"
    doAssert readFile(path) == cast[string](expected[1 ..^ 1]), label & " file"

proc checkEveryOutput() =
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  var written, partial, stored: int
  for folder in ["jpeg", "meta"]:
    for file in walkFiles(Data / folder / "*.jpg"):
      let data = cast[seq[byte]](readFile(file))
      for output in JpegOutput:
        for scale in [jscFull, jscHalf]:
          let opts = JpegOptions(output: output, scale: scale)
          for length in [data.len, data.len * 3 div 4]:
            let picture = decodeJpeg(data[0 ..< length], opts)
            let label = file.extractFilename & " " & $output & " " & $scale
            if picture.pixels.len > 0:
              if output == joStored and picture.channels > 1:
                var dst = @[7'u8]
                doAssert encodeJpeg(picture, dst) == jsBadColour, label
                doAssert dst == @[7'u8], label
                inc stored
              else:
                checkLongCall(picture, dir, label)
                checkLongCall(upright(picture), dir, label & " upright")
                inc written
                if not picture.ok:
                  inc partial
  doAssert written > 0 and partial > 0 and stored > 0

func smooth(w, h, channels: int): seq[byte] =
  result = newSeq[byte](w * h * channels)
  for y in 0 ..< h:
    for x in 0 ..< w:
      for c in 0 ..< channels:
        result[(y * w + x) * channels + c] = byte(20 + 30 * c + 2 * x + 3 * y)

proc withoutAdobe(data: seq[byte]): seq[byte] =
  ## The stream without its APP14 segment: CMYK samples are then ink amounts.
  var at = 2
  while not (data[at] == 0xFF and data[at + 1] == 0xEE):
    at += 2 + int(data[at + 2]) * 256 + int(data[at + 3])
  let length = 2 + int(data[at + 2]) * 256 + int(data[at + 3])
  result = data[0 ..< at] & data[at + length .. ^1]

proc checkSamples(expected, actual: openArray[byte], label: string) =
  # At quality 95 and 4:4:4, each sample of these smooth pictures is within 6.
  doAssert actual.len == expected.len, label & " sample count"
  for i, sample in expected:
    doAssert abs(int(sample) - int(actual[i])) <= 6,
      label & " sample " & $i & ": " & $sample & " became " & $actual[i]

proc checkRoundTrip(source: seq[byte], output: JpegOutput, label: string) =
  ## Read, write and read again, comparing ink amounts for CMYK.
  let first = decodeJpeg(source, JpegOptions(output: output))
  doAssert first.ok, label
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(quality: 95, subsampling: jss444)
  doAssert encodeJpeg(first, data, opts) == jsOk, label
  let second = decodeJpeg(data, JpegOptions(output: output))
  doAssert second.ok and second.width == first.width and second.height == first.height and
    second.channels == first.channels, label
  checkSamples(first.inkPixels, second.inkPixels, label)

block roundTrips:
  const W = 32
  const H = 24
  proc made(channels: int, opts: JpegEncodeOptions): seq[byte] =
    result = @[]
    doAssert encodeJpeg(smooth(W, H, channels), W, H, result, opts) == jsOk

  let
    grey = made(1, JpegEncodeOptions(layout: jlGrey, quality: 95))
    colour = made(3, JpegEncodeOptions(quality: 95, subsampling: jss444))
    inverted = made(4, JpegEncodeOptions(layout: jlCmyk, quality: 95))
    ycck = made(
      4,
      JpegEncodeOptions(
        layout: jlCmyk, colour: jcYcck, quality: 95, subsampling: jss444
      ),
    )
    plain = made(4, JpegEncodeOptions(layout: jlCmyk, quality: 95, inverted: jiNo)).withoutAdobe
  doAssert peekJpeg(inverted).info.inverted and peekJpeg(ycck).info.inverted
  doAssert not peekJpeg(plain).info.inverted
  doAssert peekJpeg(ycck).info.colour == jcYcck
  for output in [joStored, joGrey, joRgb, joRgba]:
    doAssert not decodeJpeg(inverted, JpegOptions(output: output)).inverted,
      $output & " reports CMYK inversion"
  checkRoundTrip(grey, joGrey, "grey")
  checkRoundTrip(colour, joRgb, "RGB")
  checkRoundTrip(colour, joRgba, "RGBA")
  checkRoundTrip(inverted, joCmyk, "CMYK inverted")
  checkRoundTrip(plain, joCmyk, "CMYK plain")
  checkRoundTrip(ycck, joCmyk, "YCCK")

proc checkInkWrites(
    picture: JpegPicture, sourceInverted: bool, colour: JpegColour, path, label: string
) =
  doAssert picture.orientation == 6, label
  let turned = upright(picture)
  doAssert turned.width == picture.height and turned.height == picture.width, label
  doAssert turned.orientation == 1 and turned.info == picture.info, label
  doAssert turned.inverted == sourceInverted,
    label & " upright changed the ink convention"
  var inks = turned.pixels
  if sourceInverted:
    inks.applyIt(255'u8 - it)
  for stored in JpegInverted:
    let
      writeLabel = label & " write " & $stored
      opts = JpegEncodeOptions(
        colour: colour, quality: 95, subsampling: jss444, inverted: stored
      )
    var bytes: seq[byte] = @[]
    doAssert encodeJpeg(turned, bytes, opts) == jsOk, writeLabel
    doAssert writeJpeg(path, turned, opts) == jsOk, writeLabel
    doAssert readFile(path) == cast[string](bytes), writeLabel & " file bytes"
    # Explicit jiNo still writes an Adobe marker; use the requested convention.
    let reread = readJpeg(path, JpegOptions(output: joCmyk, inverted: stored))
    doAssert reread.ok and reread.width == turned.width and
      reread.height == turned.height and reread.info.colour == colour, writeLabel
    var actual = reread.pixels
    if stored != jiNo:
      actual.applyIt(255'u8 - it)
    checkSamples(inks, actual, writeLabel)

block inkConventions:
  const
    W = 32
    H = 24
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  let sourcePath = dir / "source.jpg"
  for colour in [jcCmyk, jcYcck]:
    for stored in [jiNo, jiYes]:
      let sourceLabel = $colour & " stored " & $stored
      var opts = JpegEncodeOptions(
        layout: jlCmyk,
        colour: colour,
        quality: 95,
        subsampling: jss444,
        inverted: stored,
      )
      doAssert setOrientation(opts.segments, 6) == jsOk, sourceLabel
      var data: seq[byte] = @[]
      doAssert encodeJpeg(smooth(W, H, 4), W, H, data, opts) == jsOk, sourceLabel
      let marked = colour == jcYcck or stored == jiYes
      if not marked:
        data = data.withoutAdobe
      writeFile(sourcePath, data)
      let contents = readFile(sourcePath)
      for mode in JpegInverted:
        let
          decodeOpts = JpegOptions(output: joCmyk, inverted: mode)
          inverted = mode == jiYes or (mode == jiAuto and marked)
        for (reader, picture) in [
          ("bytes", decodeJpeg(data, decodeOpts)),
          ("string", decodeJpeg(contents, decodeOpts)),
          ("file", readJpeg(sourcePath, decodeOpts)),
        ]:
          let label = sourceLabel & " read " & $mode & " " & reader
          doAssert picture.ok and picture.info.colour == colour, label
          doAssert picture.info.inverted == marked, label & " marker convention"
          doAssert picture.inverted == inverted, label & " decoded ink convention"
          checkInkWrites(picture, inverted, colour, dir / "written.jpg", label)

checkEveryOutput()

block refusals:
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  let
    existing = dir / "existing.jpg"
    missing = dir / "missing.jpg"

  proc check(picture: JpegPicture, status: JpegStatus, opts = JpegEncodeOptions()) =
    let label =
      $status & " expected for " & $picture.width & " x " & $picture.height & " x " &
      $picture.channels & " " & $picture.output
    var dst = @[7'u8]
    let got = encodeJpeg(picture, dst, opts)
    doAssert got == status, label & ": " & $got
    doAssert dst == @[7'u8], label & " changed dst"
    writeFile(existing, "old")
    doAssert writeJpeg(existing, picture, opts) == status, label
    doAssert readFile(existing) == "old", label & " touched the file"
    doAssert writeJpeg(missing, picture, opts) == status, label
    doAssert not fileExists(missing), label & " made a file"

  proc filled(w, h, channels, length: int, output: JpegOutput): JpegPicture =
    JpegPicture(
      width: w,
      height: h,
      channels: channels,
      output: output,
      pixels: newSeq[byte](length),
    )

  for output in JpegOutput:
    check(decodeJpeg("", JpegOptions(output: output)), jsBadSize)
  check(JpegPicture(), jsBadSize)
  check(filled(2, 2, 4, 16, joBgr), jsBadSize)
  check(filled(2, 2, 3, 12, joBgra), jsBadSize)
  check(filled(2, 2, 3, 4, joGrey), jsBadSize)
  check(filled(2, 2, 1, 12, joRgb), jsBadSize)
  check(filled(2, 2, 5, 20, joStored), jsBadSize)
  check(filled(0, 2, 3, 0, joRgb), jsBadSize)
  check(filled(2, -1, 3, 12, joRgb), jsBadSize)
  check(filled(2, 2, 3, 11, joRgb), jsBufferSize)
  check(filled(2, 2, 3, 13, joRgb), jsBufferSize)
  check(filled(2, 2, 3, 0, joRgb), jsBufferSize)
  check(filled(70_000, 2, 3, 12, joRgb), jsTooLarge)
  check(filled(2, 2, 2, 8, joStored), jsBadColour)
  check(filled(2, 2, 3, 12, joStored), jsBadColour)
  check(filled(2, 2, 4, 16, joStored), jsBadColour)
  check(filled(2, 2, 1, 4, joGrey), jsBadColour, JpegEncodeOptions(colour: jcRgb))

  var picture = filled(2, 2, 3, 12, joRgb)
  picture.profile = newSeq[byte](127)
  for i, c in "RGB ":
    picture.profile[16 + i] = byte(c)
  check(picture, jsBadMetadata)
  picture.profile.setLen(255 * 65_519 + 1)
  check(picture, jsTooLarge)
  check(picture, jsBadMetadata, JpegEncodeOptions(segments: @[0xFF'u8]))

proc checkProfile(data, expected: openArray[byte], label: string) =
  var profile: seq[byte] = @[]
  let status = readIccProfile(data, profile)
  doAssert status == (if expected.len == 0: jsAbsent else: jsOk),
    label & " ICC status: " & $status
  doAssert profile == expected, label & " ICC bytes differ"

block shortSourceProfile:
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  let
    source = readFile(Data / "meta" / "camera.jpg")
    inputPath = dir / "source.jpg"
    outputPath = dir / "written.jpg"
  for size in [0, 40, 127, 128]:
    let label = $size & " source ICC bytes"
    var body = @("ICC_PROFILE\0\x01\x01".toOpenArrayByte(0, 13))
    body.setLen(body.len + size)
    if size >= 128:
      for i, c in "RGB ":
        body[14 + 16 + i] = byte(c)
    var segments, data, joined: seq[byte] = @[]
    doAssert addSegment(segments, 0xE2, body) == jsOk, label
    doAssert replaceMetadata(source.toOpenArrayByte(0, source.high), data, segments) ==
      jsOk, label
    let status = readIccProfile(data, joined)
    doAssert status == (if size == 0: jsBadMetadata else: jsOk), label
    doAssert joined.len == size, label
    let expected =
      if size >= 128:
        joined
      else:
        @[]
    writeFile(inputPath, data)
    for (entry, picture) in [
      ("bytes", decodeJpeg(data)),
      ("string", decodeJpeg(readFile(inputPath))),
      ("path", readJpeg(inputPath)),
    ]:
      let label = label & " via " & entry
      doAssert picture.ok, label
      var dst: seq[byte] = @[]
      let encoded = encodeJpeg(picture, dst)
      doAssert encoded == jsOk, label & " encode returned " & $encoded
      doAssert picture.profile == expected, label & " retained the wrong ICC bytes"
      checkProfile(dst, expected, label)
      doAssert writeJpeg(outputPath, picture) == jsOk, label
      doAssert readJpeg(outputPath).profile == expected, label & " after writing a file"

block turnedProfile:
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  let
    source = Data / "meta" / "camera.jpg"
    data = readFile(source)
    icc = readFile(Data / "meta" / "camera.icc")
    profile = @(icc.toOpenArrayByte(0, icc.high))
    path = dir / "upright.jpg"
  for (label, picture) in [
    ("path", upright(readJpeg(source))),
    ("bytes", upright(decodeJpeg(data.toOpenArrayByte(0, data.high)))),
  ]:
    var dst: seq[byte] = @[]
    doAssert encodeJpeg(picture, dst) == jsOk, label
    checkProfile(dst, profile, label & " to bytes")
    doAssert writeJpeg(path, picture) == jsOk, label
    let written = readFile(path)
    checkProfile(written.toOpenArrayByte(0, written.high), profile, label & " to file")
    let info = peekJpeg(dst).info
    doAssert info.width == 16 and info.height == 24 and info.orientation == 0
    doAssert info.exif == jeNone and not info.xmp

block profileColour:
  let source = Data / "meta" / "camera.jpg"
  var dst: seq[byte] = @[]
  for output in [joGrey, joRgb, joBgr, joRgba, joBgra]:
    let picture = readJpeg(source, JpegOptions(output: output))
    dst.setLen(0)
    doAssert encodeJpeg(picture, dst) == jsOk
    let expected =
      if output == joGrey:
        @[]
      else:
        picture.profile
    checkProfile(dst, expected, $output & " from RGB")

  var grey = readJpeg(Data / "jpeg" / "grey_7x5_q75.jpg", JpegOptions(output: joStored))
  grey.profile = newSeq[byte](128)
  for i, c in "GRAY":
    grey.profile[16 + i] = byte(c)
  dst.setLen(0)
  doAssert encodeJpeg(grey, dst) == jsOk
  checkProfile(dst, grey.profile, "stored grey")

  let sourceCmyk = readFile(Data / "jpeg" / "cmyk_32x24_q90.jpg")
  var cmyk = newSeq[byte](128)
  for i, c in "CMYK":
    cmyk[16 + i] = byte(c)
  var segments, profiled: seq[byte] = @[]
  doAssert addIccProfile(segments, cmyk) == jsOk
  doAssert replaceMetadata(
    sourceCmyk.toOpenArrayByte(0, sourceCmyk.high), profiled, segments
  ) == jsOk
  for output in [joRgb, joCmyk]:
    let picture = decodeJpeg(profiled, JpegOptions(output: output))
    doAssert picture.ok and picture.profile == cmyk
    dst.setLen(0)
    doAssert encodeJpeg(picture, dst) == jsOk
    let expected =
      if output == joRgb:
        @[]
      else:
        cmyk
    checkProfile(dst, expected, $output & " from CMYK")

block profileOptions:
  var picture = upright(readJpeg(Data / "meta" / "camera.jpg"))
  var opts = JpegEncodeOptions()
  var dst: seq[byte] = @[]
  var replacement = picture.profile
  replacement[^1] = replacement[^1] xor 1
  doAssert addIccProfile(opts.segments, replacement) == jsOk
  doAssert encodeJpeg(picture, dst, opts) == jsOk
  checkProfile(dst, replacement, "caller ICC")

  var without = picture
  without.profile = @[]
  dst.setLen(0)
  doAssert encodeJpeg(without, dst) == jsOk
  checkProfile(dst, [], "cleared picture ICC")

  dst.setLen(0)
  doAssert encodeJpeg(picture, dst, JpegEncodeOptions(sharedTables: true)) == jsOk,
    "shared tables with a picture profile refused"
  checkProfile(dst, [], "shared tables")

  picture.profile.setLen(65_520)
  picture.profile[^1] = 17
  opts.segments = @[]
  doAssert addComment(opts.segments, [byte('x')]) == jsOk
  let comment = opts.segments
  for i in 1 .. 2:
    dst.setLen(0)
    doAssert encodeJpeg(picture, dst, opts) == jsOk
    checkProfile(dst, picture.profile, "multi-segment ICC write " & $i)
    var count = 0
    for segment in jpegSegments(dst):
      if segment.kind == jkIcc:
        inc count
    doAssert count == 2, "profile did not span two chunks"
    doAssert opts.segments == comment, "writing a profile changed the caller's segments"

block guessedCalls:
  let dir = createTempDir("tjpegpicwrite", "")
  defer:
    removeDir(dir)
  let
    path = dir / "a.jpg"
    picture = readJpeg(Data / "jpeg" / "grey_7x5_q75.jpg")
    pixels = picture.pixels
    opts = JpegEncodeOptions(layout: picture.layoutOf)
    w = picture.width
    h = picture.height
  var
    bytes: seq[byte] = @[]
    enc: JpegEncoder
  doAssert writeJpeg(path, picture).ok
  doAssert encodeJpeg(picture, bytes).ok
  doAssert writeJpeg(path, upright(picture), JpegEncodeOptions(quality: 90)).ok
  doAssert writeJpeg(path = path, picture = picture, opts = opts).ok
  doAssert encodeJpeg(picture = picture, dst = bytes, opts = opts).ok
  doAssert writeJpeg(
    path, readJpeg(path, JpegOptions(scale: jscHalf)), JpegEncodeOptions(quality: 85)
  ).ok
  # The calls for a buffer of pixels, as before.
  doAssert encodeJpeg(pixels, w, h, bytes, opts).ok
  doAssert encodeJpeg(enc, pixels, w, h, bytes, opts).ok
  doAssert encodeJpeg(pixels = pixels, width = w, height = h, dst = bytes).ok
  doAssert writeJpeg(path, pixels, w, h, opts).ok
  doAssert writeJpeg(path, [1'u8, 2, 3], 1, 1).ok
  doAssert encodeJpeg([1'u8, 2, 3], 1, 1, bytes).ok
