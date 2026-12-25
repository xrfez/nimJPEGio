## Decoding into rows with a stride, from the top and from the bottom: the rows are those
## of a packed decode, and no byte between or behind them is written.
##
## Seen to fail, each with one part of the library broken: the stride not used by `emit`,
## or the order of the rows not turned ("rows or padding"); the fill of an MCU
## going on past the row ("rows or padding"); a stride below a row let through ("peek, short
## stride"), or given a size ("size of a short stride"); the room for the rows not tested by
## division (an OverflowDefect, in a danger build "size beyond int"); a buffer accepted for
## which no size can be told (an OverflowDefect, in a danger build "unrepresentable size")
## or one byte short ("one byte short");
## `outputSize` counting padding behind the last row ("size"); padding counted in `written`
## ("written") or against `maxSamples` ("padding against maxSamples"); either option left on
## for a `JpegPicture` ("picture").
## Run it also with `-d:jpegChecked`.

import std/[assertions, os]
import nimJPEGio
import utils/[jpegread, pitchrows]

const
  # Sizes that are no multiple of the MCU, of every sampling and kind of scan.
  Names = [
    "grey_1x1_q75",
    "grey_17x33_q75",
    "ycc444_33x17_rstrow",
    "ycc422_17x33_q75",
    "ycc420_17x33_q75",
    "ycc420_7x5_q75",
    "enc_h4_sampling_41x9",
    "enc_odd_sampling_40x27",
    "enc_two_scans_33x20",
    "enc_rst_fill_48x24",
    "progressive_420_19x1",
    "progressive_420_17x33",
    "enc_prog_rst_420_48x24",
    "cmyk_17x9_q50",
    "ycck_32x24_q90",
    "twocomp" / "two_rst2_420_60x40",
  ]
  Blank = 0xA5'u8
  Guard = 32

type Overload = enum ## The calls that decode into a caller's buffer.
  plain
  withTables
  reusing
  reusingWithTables

var shared: JpegDecoder

proc decodeInto(
    call: Overload, data: openArray[byte], dst: var openArray[byte], opts: JpegOptions
): JpegResult =
  let none = JpegTables()
  case call
  of plain:
    result = decodeJpeg(data, dst, opts)
  of withTables:
    result = decodeJpeg(data, none, dst, opts)
  of reusing:
    result = decodeJpeg(shared, data, dst, opts)
  of reusingWithTables:
    result = decodeJpeg(shared, data, none, dst, opts)

proc decodeBlank(
    call: Overload, data: openArray[byte], opts: JpegOptions, size: int
): (JpegResult, seq[byte]) =
  ## Decodes into `size` blank bytes and checks the guards on both sides of them.
  var mem = newSeq[byte](size + 2 * Guard)
  for b in mem.mitems:
    b = Blank
  let res = decodeInto(call, data, mem.toOpenArray(Guard, Guard + size - 1), opts)
  for i in 0 ..< Guard:
    doAssert mem[i] == Blank and mem[Guard + size + i] == Blank, "wrote past the buffer"
  result = (res, mem[Guard ..< Guard + size])

proc untouched(buf: openArray[byte]): bool =
  result = true
  for b in buf:
    result = result and b == Blank

type Reference = object ## A packed decode from the top, to compare with.
  res: JpegResult
  pixels: seq[byte]
  rowBytes, height: int

proc reference(data: openArray[byte], opts: JpegOptions): Reference =
  let info = peekJpeg(data, opts).info
  result.rowBytes = outputWidth(info, opts.scale) * outputChannels(info, opts.output)
  result.height = outputHeight(info, opts.scale)
  let size = result.rowBytes * result.height
  doAssert outputSize(info, opts) == size, "packed size"
  (result.res, result.pixels) = decodeBlank(plain, data, opts, size)
  doAssert result.res.written == size, "nothing decoded"

proc checkPlaced(
    data: openArray[byte],
    packed: Reference,
    opts: JpegOptions,
    call: Overload,
    label: string,
) =
  ## Decodes with a stride that fits, into exactly enough bytes, more, and one too few.
  let
    step = if opts.stride == 0: packed.rowBytes else: opts.stride
    size = (if packed.height == 1: 0 else: (packed.height - 1) * step) + packed.rowBytes
  doAssert outputSize(packed.res.info, opts) == size, label & ": size"
  for spare in [0, 9]:
    let (res, buf) = decodeBlank(call, data, opts, size + spare)
    doAssert res == packed.res, label & ": written, status or counts"
    doAssert buf ==
      placedRows(
        packed.pixels, packed.rowBytes, step, size + spare, opts.bottomUp, Blank
      ), label & ": rows or padding"
  let (res, buf) = decodeBlank(call, data, opts, size - 1)
  doAssert res.status == jsBufferSize and res.written == 0 and untouched(buf),
    label & ": one byte short"

proc checkBeyondInt(
    data: openArray[byte], packed: Reference, opts: JpegOptions, call: Overload
) =
  ## Distances with which the rows end at or beyond the largest `int`.
  let
    info = packed.res.info
    last = (high(int) - packed.rowBytes) div (packed.height - 1)
  for stride in [last, last + 1, high(int) div (packed.height - 1), high(int)]:
    var far = opts
    far.stride = stride
    let size =
      if stride == last:
        last * (packed.height - 1) + packed.rowBytes
      else:
        0
    doAssert outputSize(info, far) == size, "size beyond int, stride " & $stride
    let (res, buf) = decodeBlank(call, data, far, packed.pixels.len)
    doAssert res.status == jsBufferSize and res.written == 0 and untouched(buf),
      "unrepresentable size, stride " & $stride

proc checkShortStride(
    data: openArray[byte], packed: Reference, opts: JpegOptions, call: Overload
) =
  for stride in [packed.rowBytes - 1, 1, -1, -packed.rowBytes, low(int)]:
    if stride != 0 and stride < packed.rowBytes:
      var short = opts
      short.stride = stride
      doAssert outputSize(packed.res.info, short) == 0, "size of a short stride"
      doAssert peekJpeg(data, short).status == jsBadSize, "peek, short stride"
      let (res, buf) = decodeBlank(call, data, short, packed.pixels.len)
      doAssert res.status == jsBadSize and res.written == 0 and untouched(buf),
        "short stride " & $stride

proc checkStream(data: openArray[byte], name: string) =
  ## Every output, scale, stride and order, with the calls taking turns.
  var turn = 0
  for output in JpegOutput:
    if outputChannels(peekJpeg(data).info, output) > 0:
      for scale in JpegScale:
        var opts = JpegOptions(output: output, scale: scale, fill: 29, fillAlpha: 71)
        let packed = reference(data, opts)
        for bottomUp in [false, true]:
          opts.bottomUp = bottomUp
          var strides = @[0, packed.rowBytes, packed.rowBytes + 1, packed.rowBytes + 13]
          if packed.height == 1:
            strides.add high(int)
          for stride in strides:
            opts.stride = stride
            let label = name & " " & $opts
            checkPlaced(data, packed, opts, Overload(turn mod 4), label)
            inc turn
          if packed.height > 1:
            checkBeyondInt(data, packed, opts, Overload(turn mod 4))
          checkShortStride(data, packed, opts, Overload(turn mod 4))
          inc turn

proc scanData(data: openArray[byte]): int =
  ## Where the coded data of the first scan begins.
  result = sosAt(data)
  result += 2 + be16(data, result + 2)

block sampleLimit:
  let data = fixture("ycc420_17x33_q75")
  for bottomUp in [false, true]:
    var opts = JpegOptions(stride: 1000, bottomUp: bottomUp, maxSamples: 17 * 33 * 3)
    for call in Overload:
      doAssert peekJpeg(data, opts).ok and decodeBlank(call, data, opts, 33 * 1000)[0].ok,
        "padding against maxSamples"
    dec opts.maxSamples
    doAssert peekJpeg(data, opts).status == jsTooLarge, "samples above the limit"

block sound:
  for name in Names:
    let data = fixture(name)
    doAssert peekJpeg(data).info.width > 0, name
    checkStream(data, name)

block damagedAndCut:
  # Partial pictures: what is filled keeps to the rows too.
  var partial = 0
  for name in Names:
    let
      data = fixture(name)
      start = scanData(data)
      middle = (start + data.len) div 2
    var damaged = data
    damaged[middle] = 0xFF
    damaged[middle + 1] = 0xC8 # a marker that ends the scan
    for (stream, kind) in [(data[0 ..< middle], " cut"), (damaged, " damaged")]:
      let res = peekJpeg(stream)
      var opts = JpegOptions(output: joStored)
      let packed = reference(stream, opts)
      doAssert res.info.width > 0, name
      if packed.res.mcus < packed.res.mcusTotal:
        inc partial
      checkStream(stream, name & kind)
  doAssert partial > Names.len, "few partial pictures: " & $partial

block refused:
  # No picture is started, so no byte is touched.
  let data = fixture("ycc420_17x33_q75")
  for (stream, output, status) in [
    (data[0 ..< sosAt(data)], joRgb, jsNoScan),
    (data, joCmyk, jsBadColour),
    (data[1 .. ^1], joRgb, jsNotJpeg),
  ]:
    for call in Overload:
      let opts = JpegOptions(output: output, stride: 80, bottomUp: true)
      let (res, buf) = decodeBlank(call, stream, opts, 33 * 80)
      doAssert res.status == status and res.written == 0 and untouched(buf),
        "refused stream: " & $res.status

block pictures:
  # The calls that make a `JpegPicture` give packed rows from the top.
  for name in ["ycc420_17x33_q75", "progressive_420_17x33"]:
    let
      path = Dir / name & ".jpg"
      text = readFile(path)
      data = fixture(name)
    for scale in JpegScale:
      let expected = decodeJpeg(data, JpegOptions(scale: scale))
      doAssert expected.ok
      for stride in [low(int), -1, 0, 1, 64, 200, high(int)]:
        for bottomUp in [false, true]:
          let opts = JpegOptions(scale: scale, stride: stride, bottomUp: bottomUp)
          doAssert decodeJpeg(data, opts) == expected, "picture from bytes"
          doAssert decodeJpeg(text, opts) == expected, "picture from a string"
          doAssert readJpeg(path, opts) == expected, "picture from a file"
