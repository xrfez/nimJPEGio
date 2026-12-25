## Shared writer checks: one encode, every parameter drawn from the input's bytes.

import std/assertions
import nimJPEGio

const
  MaxPixels = 1 shl 19 ## holds one row or one column of the largest side
  Sides = [
    low(int), -1, 0, 1, 7, 8, 9, 15, 16, 17, 255, 257, 65535, 65536, 1 shl 32, high(int)
  ]
  Numbers = [
    low(int),
    -1,
    0,
    1,
    2,
    3,
    49,
    50,
    75,
    100,
    101,
    65535,
    65536,
    1 shl 32,
    high(int) - 1,
    high(int),
  ]

type
  Input = object
    data: seq[byte]
    pos: int

  Case = object
    width, height: int
    opts: JpegEncodeOptions
    pixels, before: seq[byte] ## `before` is what dst holds at the call

  Written = object
    status: JpegStatus
    dst: seq[byte]

  Picture = object
    info: JpegInfo
    pixels: seq[byte]

proc next(input: var Input): int =
  ## The next byte, zero once the input is used up.
  result = 0
  if input.pos < input.data.len:
    result = int(input.data[input.pos])
    inc input.pos

proc side(input: var Input): int =
  let kind = input.next()
  if kind < 232:
    result = 1 + input.next() mod 40
  else:
    result = Sides[input.next() mod Sides.len]

proc number(input: var Input): int =
  ## A small value or an extreme one.
  let kind = input.next()
  if kind < 128:
    result = input.next() mod 16
  elif kind < 192:
    result = input.next() - 64
  else:
    result = Numbers[input.next() mod Numbers.len]

func channels(layout: JpegLayout): int =
  case layout
  of jlGrey: 1
  of jlRgb, jlBgr: 3
  of jlRgba, jlCmyk, jlBgra: 4

func rowBytes(width: int, layout: JpegLayout): int =
  ## Zero for a width that has no row.
  if width in 1 .. 65535:
    width * channels(layout)
  else:
    0

proc options(input: var Input, width: int): JpegEncodeOptions =
  let
    layout = JpegLayout(input.next() mod (ord(high(JpegLayout)) + 1))
    row = rowBytes(width, layout)
    kind = input.next()
    stride =
      if kind < 128:
        0
      elif kind < 208:
        row + input.next() mod 9
      elif kind < 232:
        row - 1 - input.next() mod 4
      else:
        input.number()
    colour = input.next()
    quality = input.number()
    subsampling = JpegSubsampling(input.next() mod 3)
    huffman = input.next()
  result = JpegEncodeOptions(
    layout: layout,
    stride: stride,
    quality: quality,
    colour:
      if colour < 192:
        jcDefault
      else:
        JpegColour(colour mod (ord(high(JpegColour)) + 1)),
    subsampling: subsampling,
    huffman: JpegHuffman(huffman mod 2),
    progressive: (huffman and 2) != 0,
    bottomUp: (huffman and 4) != 0,
    restartInterval: input.number(),
    sharedTables: input.next() mod 2 == 1,
    inverted: JpegInverted(input.next() mod 3),
  )

func wanted(width, height: int, opts: JpegEncodeOptions): int =
  ## The bytes of input these sides need, or `MaxPixels` when that is less.
  let row = rowBytes(width, opts.layout)
  result = 0
  if row > 0 and height > 0:
    let stride =
      if opts.stride == 0:
        row
      else:
        max(opts.stride, 0)
    if height == 1:
      result = row
    elif stride <= MaxPixels div (height - 1):
      result = min((height - 1) * stride + row, MaxPixels)
    else:
      result = MaxPixels

proc caseOf(input: var Input): Case =
  let
    width = input.side()
    height = input.side()
    opts = input.options(width)
    need = wanted(width, height, opts)
    kind = input.next()
    length =
      if kind < 208:
        need
      elif kind < 232:
        need + input.next() mod 64
      elif kind < 248:
        max(need - 1 - input.next(), 0)
      else:
        input.next() mod 4
  var before = newSeq[byte](input.next() mod 48)
  for b in before.mitems:
    b = byte(input.next())
  # The rest of the input is the picture, repeated with a drift to fill it.
  let
    drift = input.next()
    rest = input.data.len - input.pos
  var pixels = newSeq[byte](length)
  if rest > 0:
    for i in 0 ..< length:
      let value = int(input.data[input.pos + i mod rest])
      pixels[i] = byte((value + drift * (i div rest)) and 255)
  result =
    Case(width: width, height: height, opts: opts, pixels: pixels, before: before)

func colourFits(opts: JpegEncodeOptions): bool =
  case opts.layout
  of jlGrey:
    opts.colour in {jcDefault, jcGrey}
  of jlRgb, jlRgba, jlBgr, jlBgra:
    opts.colour in {jcDefault, jcYCbCr, jcRgb}
  of jlCmyk:
    opts.colour in {jcDefault, jcCmyk, jcYcck}

func faults(c: Case): set[JpegStatus] =
  ## The statuses the documentation gives for what is wrong with the call. A call
  ## with several faults may report any of them; one with none succeeds.
  result = {}
  if c.opts.quality == 0:
    return {jsBadQuality} # before any other check
  let
    stride = c.opts.stride
    perPixel = channels(c.opts.layout)
  if not colourFits(c.opts):
    result.incl jsBadColour
  if c.width <= 0 or c.height <= 0:
    result.incl jsBadSize
  if c.width > 65535 or c.height > 65535:
    result.incl jsTooLarge
  if c.width > 0 and stride != 0 and (stride < 0 or stride div perPixel < c.width):
    result.incl jsBadSize
  elif c.width in 1 .. 65535 and c.height in 1 .. 65535:
    let
      row = rowBytes(c.width, c.opts.layout)
      spare = c.pixels.len - row
    if stride == 0:
      if int64(c.pixels.len) != int64(row) * c.height:
        result.incl jsBufferSize
    elif spare < 0 or (c.height > 1 and stride > spare div (c.height - 1)):
      result.incl jsBufferSize

proc encode(enc: var JpegEncoder, c: Case, opts: JpegEncodeOptions): Written =
  result = Written(dst: c.before)
  result.status = encodeJpeg(enc, c.pixels, c.width, c.height, result.dst, opts)

proc encodeFresh(c: Case): Written =
  ## Through the overload without a `JpegEncoder`.
  result = Written(dst: c.before)
  result.status = encodeJpeg(c.pixels, c.width, c.height, result.dst, c.opts)

proc encodeView(enc: var JpegEncoder, c: Case): Written =
  ## With the pixels as a view of dst, behind what it already holds.
  result = Written(dst: c.before & c.pixels)
  let first = c.before.len
  result.status = encodeJpeg(
    enc,
    result.dst.toOpenArray(first, first + c.pixels.len - 1),
    c.width,
    c.height,
    result.dst,
    c.opts,
  )

proc appended(written: Written, before: openArray[byte]): seq[byte] =
  ## The bytes after `before`, which must still be at the start.
  doAssert written.dst.len >= before.len and written.dst[0 ..< before.len] == before,
    "the start of dst changed"
  result = written.dst[before.len .. ^1]

proc decode(
    data: openArray[byte], tables: JpegTables, size: int, opts: JpegOptions
): Picture =
  result = Picture(pixels: newSeq[byte](size))
  let decoded = decodeJpeg(data, tables, result.pixels, opts)
  doAssert decoded.status == jsOk, "does not decode: " & $decoded.status
  doAssert decoded.mcus == decoded.mcusTotal, "not every MCU is good"
  doAssert decoded.written == size, "the decoded size is not the one asked for"
  result.info = decoded.info

proc checkFrame(info: JpegInfo, c: Case, model: JpegColour, shared: bool) =
  doAssert info.width == c.width and info.height == c.height,
    "the frame size is not the one asked for"
  doAssert info.restartInterval == clamp(c.opts.restartInterval, 0, 65535),
    "the restart interval is not the one asked for"
  let markedModel = if model == jcYcck and shared: jcCmyk else: model
  doAssert info.colour == markedModel, "the markers indicate a different model"
  doAssert info.progressive == c.opts.progressive,
    "the scan mode is not the one asked for"
  if model in {jcYCbCr, jcYcck}:
    let (h, v) =
      case c.opts.subsampling
      of jss420:
        (2, 2)
      of jss422:
        (2, 1)
      of jss444:
        (1, 1)
    let
      kh = if model == jcYcck: h else: 0
      kv = if model == jcYcck: v else: 0
    doAssert info.hSamp == [h, 1, 1, kh] and info.vSamp == [v, 1, 1, kv],
      "the sampling is not the one asked for"
  else:
    for i in 0 ..< info.components:
      doAssert info.hSamp[i] == 1 and info.vSamp[i] == 1, "stored model is subsampled"
  let
    four = model in {jcCmyk, jcYcck}
    adobe = (model == jcRgb or four) and not shared
    transform = if adobe and model == jcYcck: 2 else: 0
  doAssert info.adobe == adobe and info.adobeTransform == transform,
    "unexpected Adobe marker"
  doAssert info.inverted == (four and adobe), "unexpected inversion flag"

func packedRows(c: Case): seq[byte] =
  ## The picture's rows laid end to end from the top, the gaps of a wider stride
  ## left out.
  let
    row = rowBytes(c.width, c.opts.layout)
    step = if c.opts.stride == 0: row else: c.opts.stride
  result = newSeq[byte](row * c.height)
  for y in 0 ..< c.height:
    let start = (if c.opts.bottomUp: c.height - 1 - y else: y) * step
    result[y * row ..< (y + 1) * row] = c.pixels.toOpenArray(start, start + row - 1)

proc checkPictures(enc: var JpegEncoder, c: Case, output: openArray[byte]): JpegColour =
  ## The picture with its tables inside and apart, under both Huffman choices.
  var
    lengths: array[JpegHuffman, int]
    opts = c.opts
  let
    model =
      case opts.layout
      of jlGrey:
        jcGrey
      of jlRgb, jlRgba, jlBgr, jlBgra:
        (if opts.colour == jcRgb: jcRgb else: jcYCbCr)
      of jlCmyk:
        (if opts.colour == jcYcck: jcYcck else: jcCmyk)
    channels =
      case model
      of jcGrey: 1
      of jcCmyk, jcYcck: 4
      else: 3
    size = c.width * c.height * channels
    pictureOpts = JpegOptions(output: (if model == jcYcck: joCmyk else: joStored))
  var tileOpts = pictureOpts
  if model == jcYcck:
    tileOpts.colour = jcYcck
  for huffman in JpegHuffman:
    opts.huffman = huffman
    opts.sharedTables = false
    let whole = encode(enc, c, opts)
    opts.sharedTables = true
    let apart = encode(enc, c, opts)
    doAssert whole.status == jsOk and apart.status == jsOk
    var stream: seq[byte] = @[]
    doAssert writeJpegTables(opts, stream) == jsOk
    var tables: JpegTables
    doAssert readJpegTables(stream, tables) == jsOk, "the tables do not read"
    let
      inside = whole.appended(c.before)
      outside = apart.appended(c.before)
      picture = decode(inside, JpegTables(), size, pictureOpts)
      tile = decode(outside, tables, size, tileOpts)
    # A missing end marker still decodes, so the bytes have to be checked.
    for data in [inside, outside, stream]:
      doAssert data[^2 .. ^1] == @[0xff'u8, 0xd9], "no EOI at the end"
    checkFrame(picture.info, c, model, false)
    checkFrame(tile.info, c, model, true)
    result = picture.info.colour
    var expectedPixels = picture.pixels
    if channels == 4 and c.opts.inverted == jiAuto:
      # Auto tiles store ink amounts. Compare with a complete stream using
      # the same polarity so the transform sees the same sample values.
      var plain = opts
      plain.sharedTables = false
      plain.inverted = jiNo
      let complete = encode(enc, c, plain)
      doAssert complete.status == jsOk
      expectedPixels =
        decode(complete.appended(c.before), JpegTables(), size, pictureOpts).pixels
    doAssert tile.pixels == expectedPixels, "tables apart give another picture"
    lengths[huffman] = inside.len
    if huffman == c.opts.huffman:
      let expected = if c.opts.sharedTables: outside else: inside
      doAssert output == expected, "the output differs between calls"
  doAssert lengths[jhOptimised] <= lengths[jhStandard],
    "jhOptimised is longer than jhStandard"
  var tight = c
  tight.opts.stride = 0
  tight.opts.bottomUp = false
  tight.pixels = packedRows(c)
  let packed = encode(enc, tight, tight.opts)
  doAssert packed.status == jsOk, "packed rows refused: " & $packed.status
  doAssert packed.appended(c.before) == output, "stride or row order is not honoured"

proc checkTables(c: Case) =
  var written = Written(dst: c.before)
  written.status = writeJpegTables(c.opts, written.dst)
  if c.opts.quality == 0:
    doAssert written.status == jsBadQuality, "tables status: " & $written.status
    doAssert written.dst == c.before, "refused tables changed dst"
  elif colourFits(c.opts):
    doAssert written.status == jsOk, "tables refused: " & $written.status
    doAssert written.appended(c.before).len > 0
  else:
    doAssert written.status == jsBadColour, "tables status: " & $written.status
    doAssert written.dst == c.before, "refused tables changed dst"

proc probe*(
    data: openArray[byte]
): tuple[
  status: JpegStatus,
  layout: JpegLayout,
  colour: JpegColour,
  progressive, bottomUp: bool,
] {.raises: [].} =
  ## Check the calls in `data` and return the encode status, the input layout, the
  ## stored model, the scan mode and the row order.
  var input = Input(data: @data)
  # The reused encoder first does another encode from the same input, so that
  # it carries state and a finding still replays from its file.
  var enc: JpegEncoder
  let primer = input.caseOf()
  discard encode(enc, primer, primer.opts)
  let c = input.caseOf()
  checkTables(c)
  let
    reused = encode(enc, c, c.opts)
    again = encode(enc, c, c.opts)
    fresh = encodeFresh(c)
    view = encodeView(enc, c)
  doAssert again == reused, "the same call twice differs"
  doAssert fresh == reused, "a reused encoder differs from a fresh one"
  doAssert view.status == reused.status, "a view of dst changes the status"
  let expected = faults(c)
  if reused.status == jsOk:
    doAssert expected == {}, "accepted a call with faults " & $expected
    let output = reused.appended(c.before)
    doAssert view.appended(c.before & c.pixels) == output,
      "a view of dst changes the output"
    result.colour = checkPictures(enc, c, output)
    result.layout = c.opts.layout
    result.progressive = c.opts.progressive
    result.bottomUp = c.opts.bottomUp
  else:
    doAssert reused.status in expected,
      "refused with " & $reused.status & ", faults " & $expected
    doAssert reused.dst == c.before, "a refusal changed dst"
    doAssert view.dst == c.before & c.pixels, "a refusal changed dst"
  result.status = reused.status
