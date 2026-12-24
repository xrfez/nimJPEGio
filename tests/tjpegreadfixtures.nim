## The JPEG decoder: synthetic streams (tests/data/jpeg, made by
## make.py with Pillow's libjpeg-turbo and a small encoder of its own) decode to
## the samples libjpeg gives, at the sample level: stored components, RGB, and
## CMYK, YCCK, grey and RGBA outputs. Grey, YCbCr 4:4:4, 4:2:2, 4:2:0, 4:1:1,
## unusual sampling (2x1 and 1x2 chroma under 2x2 luma, 4x1, 1x4), non-interleaved
## and two-scan streams, restart intervals with fill bytes, 16-bit quantisation
## tables, RGB without colour transform, Adobe CMYK (stored inverted) and YCCK; sizes
## 1x1, 7x5, 17x33, 64x48. Tolerance: the decoder follows libjpeg (13-bit accurate
## integer IDCT, triangle chroma upsampling, 16-bit fixed point YCbCr to RGB), and
## every fixture matches exactly; the assertions allow 1 per sample because two
## compliant decoders may differ by one in the last IDCT rounding.
## Also: tables read from a separate stream (split in the test from each fixture)
## give a result identical to the whole file.
## Progressive streams (55 of the fixtures: Pillow's libjpeg default script in many
## samplings, sizes 1 to 5 wide and tall, restart intervals, grey, 4 components; and
## streams of the encoder in make.py, which writes any scan script: libjpeg's default,
## spectral selection only, DC first then one AC scan per component, successive
## approximation in 2 and 3 bits, band-split scripts, flat pictures with long end-of-band
## runs, tables defined per scan, chroma tables of their own, Huffman codes of 2 to 15
## bits) decode to exactly what libjpeg gives.
## Seen to fail (each by breaking the decoder, running this file, restoring it): the
## +128 level shift of one IDCT output changed to +127 ("rgb differs by 3");
## 2:1 chroma upsampling replaced by an empty row ("stored differs"); the
## Adobe inversion left out of the CMYK to RGB conversion ("rgb differs
## by 208"); the width test of the triangle filter taken out (the fixtures of width 1 to 4
## differ); the zero-run symbol made 15 long ("stored differs by 26"); the quantisation
## table taken from the wrong slot ("stored differs by 120").
## Removing `requiresInit` from `JpegOptions` let a plain declaration compile.
## Run it also with `-d:jpegChecked`, which turns the compiler's overflow and bounds
## checks back on in the procs that otherwise run without them, and with `-d:danger`
## and `-d:release`: `nim c -r [-d:jpegChecked|-d:release|-d:danger] tests/tjpegreadfixtures.nim`.

import std/[os, strutils]
import nimJPEGio
import utils/jpegread

static:
  doAssert not compiles(
    block:
      var opts: JpegOptions
      discard opts
  ), "JpegOptions requires an initializer"

block optionDefaults:
  var opts = JpegOptions()
  doAssert opts.output == joStored and opts.scale == jscFull and opts.colour == jcDefault and
    opts.maxWidth == 65535 and opts.maxHeight == 65535 and opts.maxSamples == 1 shl 26 and
    opts.maxSourceBlocks == 1 shl 22 and opts.maxScans == 500 and opts.fill == 0 and
    opts.fillAlpha == 0 and opts.inverted == jiAuto and opts.fancy,
    "reader option defaults"
  opts.output = joRgb
  doAssert JpegOptions(output: joRgb) == opts, "RGB output keeps the other defaults"

proc main*() =
  ## Checks every fixture against the stored libjpeg samples, then tables and colour.
  # ---------------------------------------------------------------- the fixtures

  var exact = 0
  var total = 0
  var worstRgb = 0
  var progressiveCount = 0

  for f in fixtures():
    let data = fixture(f.name)
    let pk = peekJpeg(data)
    doAssert pk.status == jsOk, f.name & ": " & $pk.status
    doAssert pk.info.width == f.w and pk.info.height == f.h and
      pk.info.components == f.comps, f.name
    doAssert pk.info.colour == colourOf(f.colour),
      f.name & ": colour " & $pk.info.colour
    doAssert pk.info.inverted == (
      f.comps == 4 and f.name.startsWith("cmyk") or f.name.startsWith("ycck") or
      f.name.startsWith("enc_four") or f.name.startsWith("progressive_cmyk") or
      f.name.startsWith("enc_prog_four")
    ), f.name
    doAssert pk.info.progressive == isProgressive(f.name)
    block one_fixture:
      # the components as stored (YCCK as CMYK)
      let o = if f.colour == "ycck": joCmyk else: joStored
      let (r, buf) = decodeFull(data, JpegOptions(output: o))
      doAssert r.ok and r.mcus == r.mcusTotal and r.mcus > 0, f.name & ": " & $r.status
      doAssert r.written == f.w * f.h * f.comps
      let exp = readBytes(Dir / f.name & ".stored")
      let d = maxDiff(buf, exp)
      doAssert d <= 1, f.name & ": stored differs by " & $d
      if isProgressive(f.name):
        doAssert d == 0, f.name & ": progressive differs by " & $d
        inc progressiveCount
      inc total
      if d == 0:
        inc exact
      # replication gives the same picture only without subsampling; it must still decode
      let r2 = decodeFull(data, JpegOptions(output: o, fancy: false))[0]
      doAssert r2.ok, f.name
      if f.hasRgb:
        let (r3, rgb) = decodeFull(data, JpegOptions(output: joRgb))
        doAssert r3.ok, f.name
        let e3 = readBytes(Dir / f.name & ".rgb")
        let d3 = maxDiff(rgb, e3)
        worstRgb = max(worstRgb, d3)
        doAssert d3 <= 1, f.name & ": rgb differs by " & $d3
        # RGBA is the same with alpha 255
        let (r4, rgba) = decodeFull(data, JpegOptions(output: joRgba))
        doAssert r4.ok and rgba.len == f.w * f.h * 4
        for i in 0 ..< f.w * f.h:
          doAssert rgba[4 * i] == rgb[3 * i] and rgba[4 * i + 1] == rgb[3 * i + 1] and
            rgba[4 * i + 2] == rgb[3 * i + 2] and rgba[4 * i + 3] == 255, f.name
      # grey: the luma of YCbCr streams, the sample of grey ones
      if f.colour == "grey" or f.colour == "ycbcr":
        let (r5, g) = decodeFull(data, JpegOptions(output: joGrey))
        doAssert r5.ok and g.len == f.w * f.h
        for i in 0 ..< g.len:
          doAssert g[i] == buf[i * f.comps], f.name
      if f.colour == "grey":
        let (r6, rgb) = decodeFull(data, JpegOptions(output: joRgb))
        doAssert r6.ok
        for i in 0 ..< f.w * f.h:
          doAssert rgb[3 * i] == buf[i] and rgb[3 * i + 1] == buf[i] and
            rgb[3 * i + 2] == buf[i]
      # a tables-only stream and an image stream without tables
      let (tabs, img) = splitTables(data)
      var t = JpegTables()
      doAssert readJpegTables(tabs, t) == jsOk, f.name
      let whole = decode(data, JpegOptions(output: o), buf.len)
      let split = decode(img, JpegOptions(output: o), buf.len, t, true)
      doAssert split[0].ok and split[1] == whole[1], f.name & ": tables API differs"
      let bare = decode(img, JpegOptions(output: o), buf.len)
      doAssert bare[0].status == jsMissingTable and bare[0].written == 0, f.name
      # the image's own tables override the shared ones
      var other = JpegTables()
      doAssert readJpegTables(splitTables(fixture("grey_64x48_q30"))[0], other) == jsOk
      let ovr = decode(data, JpegOptions(output: o), buf.len, other, true)
      doAssert ovr[0].ok and ovr[1] == whole[1], f.name & ": override"

  echo "fixtures decoded: ",
    total, ", identical to libjpeg: ", exact, ", worst RGB difference: ", worstRgb
  echo "progressive fixtures: ", progressiveCount
  doAssert total >= 40 and progressiveCount >= 50

  # ---------------------------------------------------------------- tables streams

  block tables_accumulate:
    # DQT and DHT in two streams read in turn into one object
    let d = fixture("ycc444_17x33_q75")
    var dqt = @[0xFF'u8, 0xD8]
    var dht = @[0xFF'u8, 0xD8]
    var last = 2
    for (m, s, e) in segments(d):
      if m == 0xDB:
        dqt.add d[s ..< e]
      elif m == 0xC4:
        dht.add d[s ..< e]
      last = e
    dqt.add [0xFF'u8, 0xD9]
    dht.add [0xFF'u8, 0xD9]
    var t = JpegTables()
    doAssert readJpegTables(dqt, t) == jsOk and readJpegTables(dht, t) == jsOk
    let img = splitTables(d)[1]
    let a = decode(img, JpegOptions(), 17 * 33 * 3, t, true)
    let b = decode(d, JpegOptions(), 17 * 33 * 3)
    doAssert a[0].ok and a[1] == b[1]
    # only half of the tables: the other half is missing
    var half = JpegTables()
    doAssert readJpegTables(dqt, half) == jsOk
    doAssert decode(img, JpegOptions(), 17 * 33 * 3, half, true)[0].status ==
      jsMissingTable

  block tables_refusals:
    var t = JpegTables()
    doAssert readJpegTables([], t) == jsNotJpeg
    doAssert readJpegTables([0xFF'u8, 0xD8], t) == jsOk
    doAssert readJpegTables([0xFF'u8, 0xD8, 0xFF, 0xD9], t) == jsOk
    # a frame header is not a tables stream
    let d = fixture("grey_7x5_q75")
    doAssert readJpegTables(d, t) == jsBadMarker
    # over-subscribed: three codes of length 1
    let over = [
      0xFF'u8, 0xD8, 0xFF, 0xC4, 0, 22, 0x00, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 1, 2, 3, 0xFF, 0xD9,
    ]
    doAssert readJpegTables(over, t) == jsBadTable
    # a sixteen-bit DQT with a precision of 2, and one with a table id of 4
    var badq = @[0xFF'u8, 0xD8, 0xFF, 0xDB, 0, 67, 0x20]
    for i in 0 ..< 64:
      badq.add 1
    badq.add [0xFF'u8, 0xD9]
    doAssert readJpegTables(badq, t) == jsBadTable
    badq[6] = 0x04
    doAssert readJpegTables(badq, t) == jsBadTable
    # cut inside a segment
    let (tabs, _) = splitTables(fixture("ycc420_64x48_q75"))
    for n in 0 ..< tabs.len - 2:
      var u = JpegTables()
      let s = readJpegTables(tabs.toOpenArray(0, n - 1), u)
      doAssert s in {jsNotJpeg, jsTruncated, jsOk, jsBadMarker}, $n & " " & $s

  # ---------------------------------------------------------------- the default colour rule

  block colour_rule:
    # no JFIF: ids 1 2 3 are YCbCr, the letters R G B are RGB
    let base = fixture("ycc444_7x5_q75")
    let noJfif = dropSegment(base, 0xE0)
    doAssert peekJpeg(noJfif).info.colour == jcYCbCr and not peekJpeg(noJfif).info.jfif
    var letters = @noJfif
    let sof = sofAt(letters)
    letters[sof + 10] = byte('R')
    letters[sof + 13] = byte('G')
    letters[sof + 16] = byte('B')
    doAssert peekJpeg(letters).info.colour == jcRgb
    # Adobe transform 0 / 1 / 2 on three and four components
    let rgbf = fixture("rgb_33x17_q90")
    var ad = -1
    for (m, s, e) in segments(rgbf):
      if m == 0xEE:
        ad = s + 4 + 11
    doAssert ad > 0 and rgbf[ad] == 0
    doAssert peekJpeg(rgbf).info.colour == jcRgb and peekJpeg(rgbf).info.adobe
    doAssert peekJpeg(patched(rgbf, ad, 1)).info.colour == jcYCbCr
    doAssert peekJpeg(patched(rgbf, ad, 1)).info.adobeTransform == 1
    let cm = fixture("cmyk_17x9_q50")
    var ad4 = -1
    for (m, s, e) in segments(cm):
      if m == 0xEE:
        ad4 = s + 4 + 11
    doAssert peekJpeg(cm).info.colour == jcCmyk and peekJpeg(cm).info.inverted
    doAssert peekJpeg(patched(cm, ad4, 2)).info.colour == jcYcck
    # four components without Adobe: CMYK, not inverted
    let bare = dropSegment(cm, 0xEE)
    doAssert peekJpeg(bare).info.colour == jcCmyk and not peekJpeg(bare).info.inverted
    # inversion: the same stream with and without the Adobe segment converts differently,
    # exactly by the flip
    let (_, withAd) = decodeFull(cm, JpegOptions(output: joRgb))
    let (_, noAd) = decodeFull(bare, JpegOptions(output: joRgb))
    let (_, st) = decodeFull(cm, JpegOptions(output: joStored))
    for i in 0 ..< 17 * 9:
      let r0 = (int(st[4 * i]) * int(st[4 * i + 3]) + 127) div 255
      doAssert abs(int(withAd[3 * i]) - r0) <= 1
      let r1 = ((255 - int(st[4 * i])) * (255 - int(st[4 * i + 3])) + 127) div 255
      doAssert abs(int(noAd[3 * i]) - r1) <= 1
    # a stated colour model beats the rule: an RGB stream read as YCbCr converts
    let (_, asRgb) = decodeFull(rgbf, JpegOptions(output: joRgb))
    let (_, asYcc) = decodeFull(rgbf, JpegOptions(output: joRgb, colour: jcYCbCr))
    let (_, stored) = decodeFull(rgbf, JpegOptions(output: joStored))
    doAssert asRgb == stored and asYcc != stored

  echo "tjpegreadfixtures: ok"

when isMainModule:
  main()
