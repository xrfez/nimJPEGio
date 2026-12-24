## YCCK matches libjpeg-turbo and keeps the same coefficients across scan modes.
## Refusing YCCK or its tables failed. Counting K as one block accepted a
## destination prefix beyond the output bound. Using the first and last DC slots or one baseline slot
## failed the scan write. Dropping Adobe, transform 2, the YCC conversion, or
## the fast DCT or its divisors changed the libjpeg fingerprints.
## Using the fast DCT at quality 96 and omitting the last progressive scan also failed.
## Disabling automatic inversion changed the recovered ink. Accepting a row
## narrower than its pixels changed its sentinel samples.

import std/[assertions, strutils]
import nimJPEGio
import nimJPEGio/encoder {.all.}
import nimJPEGio/[bitwriter, input]
import utils/encreference
from utils/jpegread import scanSpans

proc encoded(pixels: openArray[byte], w, h: int, opts: JpegEncodeOptions): seq[byte] =
  result = @[]
  let status = encodeJpeg(pixels, w, h, result, opts)
  doAssert status == jsOk, "YCCK image refused: " & $status

block libjpegReference:
  const reference = staticRead("data/enc/ycck.txt")
  let cases = reference.strip.splitLines
  doAssert cases.len == 132, "expected 132 libjpeg YCCK references"
  for line in cases:
    let
      fields = line.splitWhitespace
      w = parseInt(fields[0])
      h = parseInt(fields[1])
      pixels = referencePixels(w, h, 4, parseEnum[ReferencePattern](fields[3]))
      opts = JpegEncodeOptions(
        layout: jlCmyk,
        colour: jcYcck,
        quality: parseInt(fields[4]),
        subsampling: parseEnum[JpegSubsampling]("jss" & fields[5]),
        huffman: jhStandard,
        inverted: jiNo,
      )
      data = encoded(pixels, w, h, opts)
      digest = fnv1a(data).toHex.toLowerAscii
    doAssert data.len == parseInt(fields[8]) and digest == fields[9],
      "differs from libjpeg: " & line & " (got " & $data.len & " " & digest & ")"

block quality96:
  # libjpeg's accurate integer DCT at the quality where TurboJPEG switches to it.
  let
    opts = JpegEncodeOptions(
      layout: jlCmyk, colour: jcYcck, quality: 96, huffman: jhStandard, inverted: jiNo
    )
    data = encoded(referencePixels(7, 5, 4, Noise), 7, 5, opts)
  doAssert data.len == 834 and fnv1a(data) == 0x2b829d549feb999d'u64,
    "quality 96 differs from libjpeg's accurate DCT"

proc decoded(
    data: openArray[byte], n: int, opts: JpegOptions, tables = JpegTables()
): seq[byte] =
  result = newSeq[byte](n)
  let r = decodeJpeg(data, tables, result, opts)
  doAssert r.status == jsOk and r.written == n and r.mcus == r.mcusTotal,
    "incomplete YCCK decode: " & $r.status

proc factors(subsampling: JpegSubsampling): tuple[h, v: int] =
  case subsampling
  of jss420:
    (2, 2)
  of jss422:
    (2, 1)
  of jss444:
    (1, 1)

proc checkHeader(data: openArray[byte], w, h: int, opts: JpegEncodeOptions) =
  let
    header = peekJpeg(data)
    info = header.info
    (hx, vy) = factors(opts.subsampling)
    complete = not opts.sharedTables
  doAssert header.status == jsOk and info.width == w and info.height == h,
    "YCCK frame dimensions"
  doAssert info.components == 4 and info.ids == [1, 2, 3, 4], "YCCK component IDs"
  doAssert info.hSamp == [hx, 1, 1, hx] and info.vSamp == [vy, 1, 1, vy],
    "YCCK sample factors"
  doAssert info.colour == (if complete: jcYcck else: jcCmyk) and
    info.adobeTransform == (if complete: 2 else: 0) and info.adobe == complete and
    info.inverted == complete and not info.jfif, "YCCK marker model and polarity"
  doAssert info.progressive == opts.progressive and
    info.restartInterval == opts.restartInterval, "YCCK scan or restart mode"
  if opts.progressive:
    doAssert scanSpans(data).len == 18, "YCCK requires the four-component scan script"
  var dqt, dht: seq[byte] = @[]
  for marker in jpegSegments(data):
    case marker.marker
    of 0xdb:
      dqt.add data[marker.body.a]
    of 0xc4:
      dht.add data[marker.body.a]
    of 0xda:
      let chroma = if opts.progressive: 0x10'u8 else: 0x11'u8
      doAssert data[marker.body.a .. marker.body.a + 8] ==
        @[4'u8, 1, 0, 2, chroma, 3, chroma, 4, 0], "YCCK scan table selectors"
    else:
      discard
  doAssert dqt == (if complete: @[0'u8, 1] else: @[]), "YCCK quantisation slots"
  let expected =
    if opts.progressive:
      @[0'u8, 1]
    elif not complete and opts.huffman == jhStandard:
      @[]
    else:
      @[0'u8, 0x10, 1, 0x11]
  doAssert dht == expected, "YCCK Huffman slots at the first scan"

proc tablesFor(opts: JpegEncodeOptions): JpegTables =
  var stream: seq[byte] = @[]
  doAssert writeJpegTables(opts, stream) == jsOk, "YCCK tables refused"
  doAssert readJpegTables(stream, result) == jsOk, "YCCK tables unreadable"
  var slots: seq[byte] = @[]
  for marker in jpegSegments(stream):
    slots.add stream[marker.body.a]
  let expected =
    if opts.huffman == jhStandard:
      @[0'u8, 1, 0, 0x10, 1, 0x11]
    else:
      @[0'u8, 1]
  doAssert slots == expected, "YCCK abbreviated table slots"

proc inkRamp(w, h: int): seq[byte] =
  result = newSeqOfCap[byte](w * h * 4)
  for y in 0 ..< h:
    for x in 0 ..< w:
      let c = 40 + 2 * x + y
      result.add [
        byte(c), byte(c + 15 + y div 5), byte(c + 30 - x div 5), byte(60 + 3 * y + x)
      ]

proc complemented(pixels: openArray[byte]): seq[byte] =
  result = newSeq[byte](pixels.len)
  for i, sample in pixels:
    result[i] = 255'u8 - sample

proc checkScans(
    pixels: openArray[byte], w, h: int, options: JpegEncodeOptions, inverted: bool
) =
  var opts = options
  let
    output = JpegOptions(
      output: joCmyk, colour: (if opts.sharedTables: jcYcck else: jcDefault)
    )
    plain = encoded(pixels, w, h, opts)
    tables =
      if opts.sharedTables:
        tablesFor(opts)
      else:
        JpegTables()
    standard = decoded(plain, pixels.len, output, tables)
    ink =
      if inverted:
        complemented(standard)
      else:
        standard
  checkHeader(plain, w, h, opts)
  for i, sample in ink:
    # At quality 90 or 100, this smooth ink ramp stays within five levels after
    # chroma downsampling, quantisation and the two integer colour conversions.
    doAssert abs(int(sample) - int(pixels[i])) <= 5,
      "YCCK round-trip ink error at sample " & $i & " for " & $opts.subsampling
  for progressive in [false, true]:
    opts.progressive = progressive
    for huffman in JpegHuffman:
      opts.huffman = huffman
      if progressive or huffman != jhStandard:
        let
          data = encoded(pixels, w, h, opts)
          tables =
            if opts.sharedTables:
              tablesFor(opts)
            else:
              JpegTables()
          samples = decoded(data, pixels.len, output, tables)
        checkHeader(data, w, h, opts)
        doAssert samples == standard, "YCCK scan mode changed the decoded samples"

block scanModes:
  const (W, H) = (33, 23)
  let pixels = inkRamp(W, H)
  for subsampling in JpegSubsampling:
    for shared in [false, true]:
      for inverted in JpegInverted:
        for restart in [0, 1, 5]:
          let opts = JpegEncodeOptions(
            layout: jlCmyk,
            colour: jcYcck,
            quality: (if restart == 5: 90 else: 100),
            subsampling: subsampling,
            huffman: jhStandard,
            sharedTables: shared,
            inverted: inverted,
            restartInterval: restart,
          )
          checkScans(
            pixels, W, H, opts, inverted == jiYes or (inverted == jiAuto and not shared)
          )

proc checkReaderPolarity(
    data: openArray[byte], tables: JpegTables, n: int, shared: bool
) =
  let
    inverted = if shared: jiYes else: jiNo
    override = JpegOptions(output: joRgb, colour: jcYcck, inverted: inverted)
    actual = decoded(data, n * 3, override, tables)
    cmyk = decoded(data, n * 4, JpegOptions(output: joCmyk, colour: jcYcck), tables)
    light =
      if inverted == jiYes:
        cmyk
      else:
        complemented(cmyk)
    guessedPolarity =
      decoded(data, n * 3, JpegOptions(output: joRgb, colour: jcYcck), tables)
  for i, value in actual:
    let
      pixel = i div 3 * 4
      expected = (int(light[pixel + i mod 3]) * int(light[pixel + 3]) + 127) div 255
    doAssert int(value) == expected, "YCCK overridden RGB polarity"
  doAssert actual != guessedPolarity, "YCCK marker polarity matched the override"
  if shared:
    let guessedModel =
      decoded(data, n * 3, JpegOptions(output: joRgb, inverted: inverted), tables)
    doAssert actual != guessedModel, "YCCK tile model could be guessed without APP14"

block polarity:
  const (W, H) = (33, 23)
  let
    pixels = inkRamp(W, H)
    reverse = complemented(pixels)
  for subsampling in JpegSubsampling:
    for shared in [false, true]:
      var opts = JpegEncodeOptions(
        layout: jlCmyk,
        colour: jcYcck,
        quality: 100,
        subsampling: subsampling,
        sharedTables: shared,
        huffman: jhStandard,
      )
      let automatic = encoded(pixels, W, H, opts)
      opts.inverted = jiYes
      let yes = encoded(pixels, W, H, opts)
      opts.inverted = jiNo
      let no = encoded(pixels, W, H, opts)
      doAssert automatic == (if shared: no else: yes), "YCCK jiAuto polarity"
      doAssert yes == encoded(reverse, W, H, opts), "YCCK complemented storage"
      checkReaderPolarity((if shared: yes else: no), tablesFor(opts), W * H, shared)

block outputSize:
  const Side = 128
  for subsampling in JpegSubsampling:
    let
      (h, v) = factors(subsampling)
      blocks = (Side div (8 * h)) * (Side div (8 * v)) * (2 * h * v + 2)
    for progressive in [false, true]:
      var
        p: EncodePlan
        opts = JpegEncodeOptions(
          layout: jlCmyk,
          colour: jcYcck,
          subsampling: subsampling,
          progressive: progressive,
        )
      doAssert addComment(opts.segments, [1'u8, 2, 3]) == jsOk
      let
        reserve =
          if progressive:
            blocks * 6 * (BlockReserve + 4) + 6144
          else:
            blocks * BlockReserve + 2048
        prefix = high(int) - reserve - opts.segments.len
      doAssert planEncoding(opts, Side, Side, Side * Side * 4, prefix, p) == jsOk,
        "YCCK reserve fits remaining output capacity"
      doAssert planEncoding(opts, Side, Side, Side * Side * 4, prefix + 1, p) ==
        jsTooLarge, "YCCK reserve exceeds remaining output capacity"

block metadata:
  const Comment = [0x6f'u8, 0x6b, 0xff]
  let pixels = [20'u8, 40, 80, 160]
  for progressive in [false, true]:
    var opts =
      JpegEncodeOptions(layout: jlCmyk, colour: jcYcck, progressive: progressive)
    var plainTables: seq[byte] = @[]
    doAssert writeJpegTables(opts, plainTables) == jsOk
    doAssert addComment(opts.segments, Comment) == jsOk
    let data = encoded(pixels, 1, 1, opts)
    var markers: seq[int] = @[]
    for marker in jpegSegments(data):
      markers.add marker.marker
      if marker.kind == jkComment:
        doAssert data[marker.body] == @Comment, "YCCK comment bytes"
    doAssert markers[0 .. 3] == @[0xee, 0xfe, 0xdb, 0xdb], "YCCK metadata order"
    var alias = opts
    doAssert encodeJpeg(pixels, 1, 1, alias.segments, alias) == jsOk and
      alias.segments == opts.segments & data, "YCCK metadata destination alias"
    var tables: seq[byte] = @[]
    doAssert writeJpegTables(opts, tables) == jsOk and tables == plainTables,
      "YCCK tables carry image metadata"
    opts.sharedTables = true
    var dst = @[77'u8]
    doAssert encodeJpeg(pixels, 1, 1, dst, opts) == jsBadMetadata and dst == @[77'u8],
      "YCCK tile accepted segments"
    doAssert writeJpegTables(opts, dst) == jsBadMetadata and dst == @[77'u8],
      "YCCK tile tables accepted segments"
    opts.sharedTables = false
    opts.segments.setLen(0)
    opts.density = JpegDensity(x: 300, y: 300, unit: juInch)
    doAssert encodeJpeg(pixels, 1, 1, dst, opts) == jsBadMetadata and dst == @[77'u8],
      "YCCK accepted nondefault density"
    doAssert writeJpegTables(opts, dst) == jsBadMetadata and dst == @[77'u8],
      "YCCK tables accepted nondefault density"

block reuse:
  const (W, H) = (17, 9)
  let
    rgb = referencePixels(W, H, 3, Noise)
    cmyk = referencePixels(W, H, 4, Noise)
  var
    enc: JpegEncoder
    dst = @[3'u8]
    expected = @[3'u8]
  for progressive in [false, true, false]:
    for (layout, colour) in [
      (jlRgb, jcYCbCr), (jlCmyk, jcCmyk), (jlCmyk, jcYcck), (jlCmyk, jcDefault)
    ]:
      let
        pixels = if layout == jlCmyk: cmyk else: rgb
        opts =
          JpegEncodeOptions(layout: layout, colour: colour, progressive: progressive)
      expected.add encoded(pixels, W, H, opts)
      doAssert enc.encodeJpeg(pixels, W, H, dst, opts) == jsOk
      doAssert dst == expected, "reused encoder changed " & $colour & " bytes"

block sides:
  for w in 1 .. 200:
    let
      h = 201 - w
      opts = JpegEncodeOptions(layout: jlCmyk, colour: jcYcck)
      pixels = referencePixels(w, h, 4, Flat)
      data = encoded(pixels, w, h, opts)
    checkHeader(data, w, h, opts)
    discard decoded(data, pixels.len, JpegOptions(output: joCmyk))

block rowBounds:
  let pixels = [20'u8, 40, 80, 160, 80, 40, 20, 70]
  var
    y = [42'u8, 42]
    cb = y
    cr = y
    k = y
  ycckRow(pixels, y, cb, cr, k, 2, 1, false)
  doAssert y == [42'u8, 42] and cb == y and cr == y and k == y,
    "YCCK row accepted padding shorter than its width"
