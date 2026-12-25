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

import std/[assertions, os, sequtils, tempfiles]
import nimJPEGio

const Data = currentSourcePath().parentDir / "data"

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

proc checkLongCall(picture: JpegPicture, dir, label: string) =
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
