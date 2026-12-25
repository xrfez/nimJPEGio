## JPEGs of two components, which nothing in the file gives a meaning: `joStored` gives
## both samples of a pixel and `joGrey` the first, every other output and every colour
## model the caller names is `jsBadColour`, with whole headers.
##
## The streams in `data/jpeg/twocomp` are from `data/jpeg/make.py`, and the samples beside
## them are libjpeg's (`reference.nim` there): 4:4:4, 4:2:2, 4:2:0, 4:4:0 with a scan for
## each component, a first component at half size, restart markers, progressive.
##
## Seen to fail, each with one part broken: two components refused in the frame header, in
## the layout or in the reduced layout's channel check ("jsComponents", "jsBadColour");
## the rows not interleaved, or the two changed over ("differs from libjpeg"); RGB given
## channels, or a forced model let through ("jsOk"); the first component not taken for
## grey ("not the first component"); `upright` refusing two channels, or turning four
## ("turned"); a picture of two channels written as grey ("jsBadSize"); two components
## refused by `replaceMetadata` ("jsComponents"); the row interleaver called for no row,
## for a short row or past the buffer ("wrote").
## Run it also with `-d:jpegChecked`.

import std/[assertions, os, sequtils, tempfiles]
import nimJPEGio
import utils/[jpegread, packrows]

const
  Names = [
    "two_444_33x17", "two_422_35x19", "two_420_35x19", "two_first_low_35x19",
    "two_rst2_420_60x40", "two_scans_440_35x40", "two_prog_420_35x19",
  ]
  Refused = {low(JpegOutput) .. high(JpegOutput)} - {joStored, joGrey}

proc stream(name: string): seq[byte] =
  fixture("twocomp" / name)

func first(stored: openArray[byte]): seq[byte] =
  ## The first sample of every pixel.
  for i in countup(0, stored.high, 2):
    result.add stored[i]

proc checkPicture(
    data: seq[byte], opts: JpegOptions, expected: seq[byte], label: string
) =
  ## Peek, size, buffer and picture agree and give `expected`.
  let
    peeked = peekJpeg(data, opts)
    channels = if opts.output == joStored: 2 else: 1
  doAssert peeked.ok, label & " peek: " & $peeked.status
  doAssert outputChannels(peeked.info, opts.output) == channels, label
  doAssert outputSize(peeked.info, opts) == expected.len, label & " size"
  let (res, pixels) = decode(data, opts, expected.len)
  doAssert res.ok and res.written == expected.len and res.mcus == res.mcusTotal,
    label & ": " & $res.status
  let what =
    if opts.output == joStored:
      " differs from libjpeg"
    else:
      " is not the first component"
  doAssert pixels == expected, label & what
  let picture = decodeJpeg(data, opts)
  doAssert picture.ok and picture.pixels == expected, label & " picture"
  doAssert picture.channels == channels and picture.output == opts.output and
    not picture.inverted, label & " picture layout"
  doAssert (picture.width, picture.height) ==
    (outputWidth(res.info, opts.scale), outputHeight(res.info, opts.scale)), label

block libjpegSamples:
  for name in Names:
    let data = stream(name)
    let info = peekJpeg(data).info
    for fancy in [true, false]:
      let file = Dir / "twocomp" / name & (if fancy: ".stored" else: ".plain")
      let samples = readBytes(file)
      var at = 0
      for scale in JpegScale:
        let label = name & " " & $scale & " fancy " & $fancy
        let size = 2 * outputWidth(info, scale) * outputHeight(info, scale)
        let expected = samples[at ..< at + size]
        at += size
        var opts = JpegOptions(output: joStored, scale: scale, fancy: fancy)
        checkPicture(data, opts, expected, label)
        opts.output = joGrey
        checkPicture(data, opts, expected.first, label & " grey")
      doAssert at == samples.len, file

block rowBounds:
  # The interleaver runs without checks, so what does not fit must not reach it.
  let rows = [@[1'u8, 2, 3], @[4'u8, 5, 6], @[7'u8, 8, 9], @[10'u8, 11, 12]]
  var dst = newSeq[byte](14)
  packStored(rows, 2, 3, dst, 5)
  doAssert dst == [0'u8, 0, 0, 0, 0, 1, 4, 2, 5, 3, 6, 0, 0, 0]
  let before = dst
  packStored(rows, 0, 3, dst, 0)
  doAssert dst == before, "no row: wrote"
  packStored([rows[0], rows[1][0 .. 1], @[], @[]], 2, 3, dst, 0)
  doAssert dst == before, "a short second row: wrote"
  packStored(rows, 2, 3, dst.toOpenArray(0, 9), 6)
  doAssert dst == before, "a row past the buffer: wrote"

block sharedTables:
  for name in Names:
    let (tableStream, image) = splitTables(stream(name))
    var tables: JpegTables
    doAssert readJpegTables(tableStream, tables) == jsOk, name
    for output in [joStored, joGrey]:
      let opts = JpegOptions(output: output)
      let whole = decodeJpeg(stream(name), opts)
      let (res, pixels) = decode(image, opts, whole.pixels.len, tables, true)
      doAssert res.ok and pixels == whole.pixels, name & " with tables apart"

proc checkRefused(data: seq[byte], opts: JpegOptions, label: string) =
  ## Refused by peek and decode, with whole headers and nothing written.
  let peeked = peekJpeg(data, opts)
  doAssert peeked.status == jsBadColour, label & " peek: " & $peeked.status
  let info = peeked.info
  doAssert info.components == 2 and info.colour == jcDefault and not info.inverted,
    label
  doAssert info.width > 0 and info.height > 0 and info.precision == 8, label
  var pixels = newSeqWith(info.width * info.height * 4, 0xA5'u8)
  let res = decodeJpeg(data, pixels, opts)
  doAssert res.status == jsBadColour and res.info == info and res.written == 0,
    label & ": " & $res.status
  doAssert pixels.allIt(it == 0xA5), label & " wrote pixels"
  let picture = decodeJpeg(data, opts)
  doAssert picture.status == jsBadColour and picture.info == info and
    picture.pixels.len == 0 and picture.channels == 0, label & " picture"

block noMeaning:
  let plain = stream("two_422_35x19")
  doAssert decodeJpeg(plain).status == jsBadColour, "default output"
  # The marks that settle three or four components say nothing about two.
  let body = "Adobe\0\x64\0\0\0\0\x01"
  let segment = @[0xFF'u8, 0xEE, 0, 14] & @(body.toOpenArrayByte(0, body.high))
  let adobe = plain[0 ..< 2] & segment & plain[2 .. ^1]
  doAssert peekJpeg(adobe).info.adobe
  for data in [plain, adobe, stream("two_420_35x19"), stream("two_prog_420_35x19")]:
    for scale in JpegScale:
      for output in Refused:
        doAssert outputChannels(peekJpeg(data).info, output) == 0, $output
        let opts = JpegOptions(output: output, scale: scale)
        doAssert outputSize(peekJpeg(data).info, opts) == 0, $output
        checkRefused(data, opts, $output & " " & $scale)
      for colour in succ(jcDefault) .. high(JpegColour):
        for output in [joStored, joGrey]:
          let opts = JpegOptions(output: output, scale: scale, colour: colour)
          checkRefused(data, opts, $output & " as " & $colour)
  doAssert decodeJpeg(adobe, Stored).pixels == decodeJpeg(plain, Stored).pixels

block limits:
  let data = stream("two_444_33x17")
  for output in [joStored, joGrey]: # both count the two components of the source
    var opts = JpegOptions(output: output, maxSamples: 2 * 33 * 17)
    doAssert decodeJpeg(data, opts).ok, "at the limit"
    dec opts.maxSamples
    doAssert peekJpeg(data, opts).status == jsTooLarge, "peek above the limit"
    doAssert decodeJpeg(data, opts).status == jsTooLarge, "above the limit"
  let size = 2 * 33 * 17
  var pixels = newSeq[byte](size)
  doAssert decodeJpeg(data, pixels.toOpenArray(0, size - 2), Stored).status ==
    jsBufferSize, "short buffer"

proc checkDamaged(data: seq[byte], whole: int, label: string): JpegResult =
  ## Grey is the first of the stored samples, filled where they are, and counts the same.
  for scale in JpegScale:
    for fancy in [true, false]:
      var opts = JpegOptions(output: joStored, scale: scale, fancy: fancy, fill: 0x55)
      let size = outputSize(peekJpeg(data).info, opts)
      let (stored, pixels) = decode(data, opts, size)
      opts.output = joGrey
      let (grey, greyPixels) = decode(data, opts, size div 2)
      doAssert stored.written == size and grey.written == size div 2, label
      doAssert (grey.status, grey.mcus) == (stored.status, stored.mcus), label
      doAssert greyPixels == pixels.first, label & " grey is not the first component"
      if result.written == 0:
        result = stored
      doAssert (stored.status, stored.mcus, stored.mcusTotal) ==
        (result.status, result.mcus, whole), label & " " & $scale

block damaged:
  for name in Names:
    let data = stream(name)
    let whole = peekJpeg(data).mcusTotal
    let begin = sosAt(data) + 2 + be16(data, sosAt(data) + 2)
    var partial = 0
    for step in 1 .. 9:
      let at = begin + (data.len - begin) * step div 10
      let cut = checkDamaged(data[0 ..< at], whole, name & " cut at " & $at)
      doAssert cut.status == jsTruncated, name & ": " & $cut.status
      partial += ord(cut.mcus in 1 ..< whole)
      var broken = data
      broken[at] = broken[at] xor 0x5A
      discard checkDamaged(broken, whole, name & " changed at " & $at)
    doAssert partial > 0 or name == "two_prog_420_35x19", name

block fill:
  # 5 x 3 MCUs of one block for each component: those before the cut are whole.
  let data = stream("two_444_33x17")
  let full = decodeJpeg(data, Stored).pixels
  let opts = JpegOptions(output: joStored, fill: 0x55)
  let cut = decodeJpeg(data[0 ..< data.len * 3 div 4], opts)
  doAssert cut.status == jsTruncated
  let good = decode(data[0 ..< data.len * 3 div 4], opts, full.len)[0].mcus
  doAssert good in 1 .. 14
  for i, sample in cut.pixels:
    let (x, y) = (i div 2 mod 33, i div 66)
    let expected =
      if y div 8 * 5 + x div 8 < good:
        full[i]
      else:
        0x55'u8
    doAssert sample == expected, "sample " & $i

block oneComponentMissing:
  # An MCU counts only with both components, also where grey shows the first alone.
  let data = stream("two_scans_440_35x40")
  var second = sosAt(data) + 2
  while not (data[second] == 0xFF and data[second + 1] == 0xDA):
    inc second
  for output in [joStored, joGrey]:
    let opts = JpegOptions(output: output, fill: 0x55)
    let picture = decodeJpeg(data[0 ..< second], opts)
    let res = decode(data[0 ..< second], opts, picture.pixels.len)[0]
    doAssert res.status == jsTruncated and res.mcus == 0, $output & ": " & $res.mcus
    doAssert picture.pixels.len > 0 and picture.pixels.allIt(it == 0x55), $output

func turned(picture: JpegPicture, orientation: int): seq[byte] =
  ## Two channels in display order, by EXIF's table.
  let (w, h) = (picture.width, picture.height)
  let across = if orientation >= 5: h else: w
  result = newSeq[byte](picture.pixels.len)
  for y in 0 ..< h:
    for x in 0 ..< w:
      let (right, down) = (w - 1 - x, h - 1 - y)
      let (u, v) = [
        (x, y),
        (right, y),
        (right, down),
        (x, down),
        (y, x),
        (down, x),
        (down, right),
        (y, right),
      ][orientation - 1]
      for c in 0 .. 1:
        result[(v * across + u) * 2 + c] = picture.pixels[(y * w + x) * 2 + c]

block orientationAndMetadata:
  for name in Names:
    let data = stream(name)
    let whole = decodeJpeg(data, Stored)
    for orientation in 1 .. 8:
      let label = name & " orientation " & $orientation
      var segments, marked, stripped: seq[byte] = @[]
      doAssert setOrientation(segments, orientation) == jsOk
      segments.add [0xFF'u8, 0xFE, 0, 4, 65, 66] # a comment, for `stripMetadata` to drop
      let status = replaceMetadata(data, marked, segments)
      doAssert status == jsOk, label & ": " & $status
      doAssert stripMetadata(marked, stripped) == jsOk and stripped.len < marked.len,
        label
      for copy in [marked, stripped]:
        let picture = decodeJpeg(copy, Stored)
        doAssert picture.ok and picture.pixels == whole.pixels, label & " copy"
        doAssert max(picture.orientation, 1) == orientation, label
        let shown = upright(picture)
        doAssert shown.orientation == 1 and shown.channels == 2, label
        doAssert shown.pixels == picture.turned(orientation), label & " turned"
        let axes =
          if orientation >= 5:
            (picture.height, picture.width)
          else:
            (picture.width, picture.height)
        doAssert (shown.width, shown.height) == axes, label & " axes"

block writing:
  let dir = createTempDir("tjpegtwocomp", "")
  defer:
    removeDir(dir)
  let path = dir / "out.jpg"
  let data = stream("two_420_35x19")
  let stored = decodeJpeg(data, Stored)
  for picture in [stored, upright(stored)]:
    var dst = @[7'u8]
    let status = encodeJpeg(picture, dst)
    doAssert status == jsBadColour, "two stored components: " & $status
    doAssert dst == @[7'u8], "a refusal wrote"
    doAssert writeJpeg(path, picture) == jsBadColour, "file of two stored components"
    doAssert not fileExists(path), "a refusal left a file"
  # The first component alone is a grey picture like any other.
  let grey = decodeJpeg(data, JpegOptions(output: joGrey))
  doAssert writeJpeg(path, grey) == jsOk
  let read = readJpeg(path, Stored)
  doAssert read.ok and read.info.components == 1 and read.info.colour == jcGrey
  # A file is read like the bytes, and says as much when it is refused.
  writeFile(path, data)
  doAssert readJpeg(path, Stored) == stored
  let refused = readJpeg(path)
  doAssert refused.status == jsBadColour and refused.info.components == 2
  doAssert describe(refused.status) ==
    "the colour model or output does not fit the components"
