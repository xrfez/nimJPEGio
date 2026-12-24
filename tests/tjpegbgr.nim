## Writing the rows in RGB order made the colour comparison fail.
## Skipping the opaque BGRA interleaver failed the alpha comparison.
## Leaving BGRA out of the fill-alpha check failed the partial alpha comparison.

import std/[assertions, os]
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
