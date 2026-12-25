## Writing the rows in RGB order made the colour comparison fail.
## Skipping the opaque BGRA interleaver failed the alpha comparison.
## Leaving BGRA out of the fill-alpha check failed the partial alpha comparison.
## Skipping grey row replication caused a nil read in the BGR interleaver.
## Reading BGR input in RGB order changed the encoded bytes.
## Reusing the Annex K tables in progressive scans changed the abbreviated bytes.

import std/[assertions, os, tempfiles]
import nimJPEGio

const Data = currentSourcePath().parentDir / "data" / "jpeg"

proc checkSwapped(rgb, bgr: openArray[byte], channels: int, label: string) =
  doAssert bgr.len == rgb.len, label & " byte count"
  for i in countup(0, rgb.high, channels):
    doAssert bgr[i] == rgb[i + 2] and bgr[i + 1] == rgb[i + 1] and bgr[i + 2] == rgb[i],
      label & " colour order"
    if channels == 4:
      doAssert bgr[i + 3] == rgb[i + 3], label & " alpha"

proc checkDecode(path, data: string, model: JpegColour) =
  let bytes = cast[seq[byte]](data)
  for scale in JpegScale:
    for fancy in [false, true]:
      for (rgb, bgr, channels) in [(joRgb, joBgr, 3), (joRgba, joBgra, 4)]:
        let
          label = path.extractFilename & " " & $scale & " " & $fancy & " " & $bgr
          opts = JpegOptions(output: bgr, scale: scale, fancy: fancy)
          header = peekJpeg(data, opts)
          size =
            outputWidth(header.info, scale) * outputHeight(header.info, scale) * channels
        doAssert header.ok and header.info.colour == model, label & " header"
        doAssert outputChannels(header.info, bgr) == channels, label & " channels"
        doAssert outputSize(header.info, opts) == size, label & " output size"
        var expectedOpts = opts
        expectedOpts.output = rgb
        let expected = decodeJpeg(bytes, expectedOpts)
        doAssert expected.ok and expected.pixels.len == size, label & " reference"
        var pixels = newSeq[byte](size + 1)
        pixels[^1] = 19
        let res = decodeJpeg(bytes, pixels, opts)
        doAssert res.ok and res.written == size and pixels[^1] == 19, label & " buffer"
        checkSwapped(expected.pixels, pixels.toOpenArray(0, size - 1), channels, label)
        let picture = decodeJpeg(data, opts)
        doAssert picture.ok and picture.output == bgr and picture.channels == channels and
          picture.width == expected.width and picture.height == expected.height,
          label & " picture"
        doAssert picture.pixels == pixels[0 ..< size], label & " string decode"
        doAssert readJpeg(path, opts) == picture, label & " file decode"

block models:
  for (name, model) in [
    ("grey_17x33_q75", jcGrey),
    ("ycc420_17x33_q75", jcYCbCr),
    ("progressive_420_17x33", jcYCbCr),
    ("rgb_33x17_q90", jcRgb),
    ("cmyk_32x24_q90", jcCmyk),
    ("ycck_32x24_q90", jcYcck),
  ]:
    let path = Data / (name & ".jpg")
    checkDecode(path, readFile(path), model)

block limits:
  let data = cast[seq[byte]](readFile(Data / "grey_17x33_q75.jpg"))
  for scale in JpegScale:
    for output in [joBgr, joBgra]:
      var opts = JpegOptions(output: output, scale: scale)
      let size = outputSize(peekJpeg(data, opts).info, opts)
      var pixels = newSeq[byte](size)
      opts.maxSamples = size
      doAssert peekJpeg(data, opts).ok, "peek at sample limit"
      doAssert decodeJpeg(data, pixels, opts).ok, "decode at sample limit"
      opts.maxSamples = size - 1
      doAssert peekJpeg(data, opts).status == jsTooLarge, "peek above sample limit"
      doAssert decodeJpeg(data, pixels, opts).status == jsTooLarge,
        "decode above sample limit"
      opts.maxSamples = size
      doAssert decodeJpeg(data, pixels.toOpenArray(0, size - 2), opts).status ==
        jsBufferSize, "short output buffer"

block partial:
  var data = cast[seq[byte]](readFile(Data / "ycc420_64x48_rst2.jpg"))
  for i in 2 ..< data.high:
    if data[i] == 255 and data[i + 1] == 0xd0:
      data.setLen(i)
      break
  for scale in JpegScale:
    for fancy in [false, true]:
      for (rgb, bgr, channels) in [(joRgb, joBgr, 3), (joRgba, joBgra, 4)]:
        var opts =
          JpegOptions(output: rgb, scale: scale, fancy: fancy, fill: 29, fillAlpha: 71)
        let expected = decodeJpeg(data, opts)
        opts.output = bgr
        let picture = decodeJpeg(data, opts)
        var pixels = newSeq[byte](expected.pixels.len)
        let res = decodeJpeg(data, pixels, opts)
        doAssert res.status == jsTruncated and res.mcus > 0 and res.mcus < res.mcusTotal,
          "partial fixture"
        doAssert picture.status == res.status and picture.pixels == pixels,
          "partial picture"
        checkSwapped(expected.pixels, picture.pixels, channels, $bgr & " partial")
        let tail = picture.pixels[^channels .. ^1]
        let fill =
          if channels == 4:
            @[29'u8, 29, 29, 71]
          else:
            @[29'u8, 29, 29]
        doAssert tail == fill, "partial fill"

proc paddedRows(picture: JpegPicture, stride: int): seq[byte] =
  let rowBytes = picture.width * picture.channels
  result = newSeq[byte]((picture.height - 1) * stride + rowBytes)
  for y in 0 ..< picture.height:
    let start = y * rowBytes
    result[y * stride ..< y * stride + rowBytes] =
      picture.pixels.toOpenArray(start, start + rowBytes - 1)

proc checkEncodeRows(
    rgb, bgr: JpegPicture, opts: JpegEncodeOptions, layout: JpegLayout, path: string
) =
  let
    w = rgb.width
    h = rgb.height
    label =
      $layout & " " & $opts.colour & " " & $opts.subsampling & " " & $opts.progressive
  var expected, packed, strided: seq[byte] = @[]
  doAssert encodeJpeg(rgb.pixels, w, h, expected, opts) == jsOk, label & " reference"
  var bgrOpts = opts
  bgrOpts.layout = layout
  doAssert encodeJpeg(bgr.pixels, w, h, packed, bgrOpts) == jsOk,
    label & " packed status"
  doAssert packed == expected, label & " packed bytes"
  bgrOpts.stride = w * bgr.channels + 7
  let rows = paddedRows(bgr, bgrOpts.stride)
  var enc: JpegEncoder
  doAssert encodeJpeg(enc, rows, w, h, strided, bgrOpts) == jsOk,
    label & " stride status"
  doAssert strided == expected, label & " stride bytes"
  doAssert writeJpeg(path, rows, w, h, bgrOpts) == jsOk, label & " file status"
  doAssert readFile(path) == cast[string](expected), label & " file bytes"

proc checkCallerTables(
    rgb, bgr: JpegPicture, opts: JpegEncodeOptions, layout: JpegLayout
) =
  var tableOpts = opts
  tableOpts.huffman = jhStandard
  tableOpts.sharedTables = true
  var encodedTables, expected, bgrTables, tile: seq[byte] = @[]
  doAssert writeJpegTables(tableOpts, encodedTables) == jsOk, "reference tables"
  var tables: JpegTables
  doAssert readJpegTables(encodedTables, tables) == jsOk, "caller tables"
  doAssert encodeJpeg(rgb.pixels, rgb.width, rgb.height, expected, tableOpts) == jsOk,
    "reference tile"
  tableOpts.layout = layout
  doAssert writeJpegTables(tableOpts, bgrTables) == jsOk and bgrTables == encodedTables,
    "BGR changed the tables stream"
  var enc: JpegEncoder
  tableOpts.stride = bgr.width * bgr.channels + 7
  let rows = paddedRows(bgr, tableOpts.stride)
  doAssert encodeJpeg(enc, rows, bgr.width, bgr.height, tables, tile, tableOpts) == jsOk,
    "BGR caller-table encode"
  doAssert tile == expected, "BGR caller-table bytes differ from ordinary shared encode"
  let decodeOpts = JpegOptions(output: bgr.output, colour: opts.colour)
  var pixels = newSeq[byte](bgr.pixels.len)
  let res = decodeJpeg(tile, tables, pixels, decodeOpts)
  doAssert res.ok and res.written == pixels.len, "BGR caller-table decode"

proc checkEncodePicture(rgb, bgr: JpegPicture, path: string) =
  let opts = JpegEncodeOptions(layout: jlGrey, stride: 19)
  var expected, encoded: seq[byte] = @[]
  doAssert encodeJpeg(rgb, expected, opts) == jsOk, "reference picture"
  doAssert encodeJpeg(bgr, encoded, opts) == jsOk, "BGR picture encode"
  doAssert encoded == expected, "BGR picture changed file bytes"
  doAssert writeJpeg(path, bgr, opts) == jsOk, "BGR picture write"
  doAssert readFile(path) == cast[string](expected), "BGR picture file bytes"

block writing:
  let dir = createTempDir("tjpegbgr", "")
  defer:
    removeDir(dir)
  let path = dir / "out.jpg"
  let data = readFile(Data / "rgb_33x17_q90.jpg")
  for (rgbOutput, bgrOutput, rgbLayout, bgrLayout) in [
    (joRgb, joBgr, jlRgb, jlBgr), (joRgba, joBgra, jlRgba, jlBgra)
  ]:
    var rgb = decodeJpeg(data, JpegOptions(output: rgbOutput))
    var bgr = decodeJpeg(data, JpegOptions(output: bgrOutput))
    doAssert rgb.ok and bgr.ok, "writer fixture"
    if bgr.channels == 4:
      for i in countup(3, bgr.pixels.high, 4):
        bgr.pixels[i] = byte(i mod 256)
    for sampling in JpegSubsampling:
      for colour in [jcDefault, jcYCbCr, jcRgb]:
        for progressive in [false, true]:
          let opts = JpegEncodeOptions(
            layout: rgbLayout,
            colour: colour,
            subsampling: sampling,
            progressive: progressive,
          )
          checkEncodeRows(rgb, bgr, opts, bgrLayout, path)
          checkCallerTables(rgb, bgr, opts, bgrLayout)
    checkEncodePicture(rgb, bgr, path)
    rgb.orientation = 6
    bgr.orientation = 6
    let turned = upright(bgr)
    doAssert turned.output == bgrOutput and turned.width == bgr.height and
      turned.height == bgr.width, "upright BGR layout and size"
    checkEncodePicture(upright(rgb), turned, path)
