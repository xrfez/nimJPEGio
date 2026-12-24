## The JPEG decoder: synthetic streams (tests/data/jpeg, made by
## make.py with Pillow's libjpeg-turbo and a small encoder of its own) decode to
## the samples libjpeg gives, at the sample level: stored components, RGB, and
## CMYK, YCCK, grey and RGBA outputs. Grey, YCbCr 4:4:4, 4:2:2, 4:2:0, 4:1:1
## (an unusual sampling is below),
## unusual sampling (2x1 and 1x2 chroma under 2x2 luma, 4x1, 1x4), non-interleaved
## and two-scan streams, restart intervals with fill bytes, 16-bit quantisation
## tables, RGB without colour transform, Adobe CMYK (stored inverted) and YCCK; sizes
## 1x1, 7x5, 17x33, 64x48. Tolerance: the decoder follows libjpeg (13-bit accurate
## integer IDCT, triangle chroma upsampling, 16-bit fixed point YCbCr to RGB), and
## every fixture matches exactly; the assertions allow 1 per sample because two
## compliant decoders may differ by one in the last IDCT rounding.
## Also: tables read from a separate stream (split in the test from each fixture)
## give a result identical to the whole file; refusals each by their status;
## streams cut at every byte, every single-byte change of small files, random
## splices, a header claiming 65535 x 65535, bad sampling, over-subscribed
## tables, a padded plane size over its cap (seen to fail with the cap tested only by
## the decode: "peek skips the plane cap"), a missing table, restart markers out of order, a partial picture
## whose decoded MCUs equal the full decode and whose rest is the fill value.
## Every decode runs with a guard of bytes after the buffer, checked each time.
##
## Progressive streams (55 of the fixtures: Pillow's libjpeg default script in many
## samplings, sizes 1 to 5 wide and tall, restart intervals, grey, 4 components; and
## streams of the encoder in make.py, which writes any scan script: libjpeg's default,
## spectral selection only, DC first then one AC scan per component, successive
## approximation in 2 and 3 bits, band-split scripts, flat pictures with long end-of-band
## runs, tables defined per scan, chroma tables of their own, Huffman codes of 2 to 15
## bits) decode to exactly what libjpeg gives. Also: every rule of the scan script broken
## in one scan of a valid stream (refinement before first, overlapping bands, a bit
## skipped, Ah/Al not following, Se below Ss, a DC scan with Se 5, an AC scan of two
## components, a repeated scan) is refused with the picture of the earlier scans kept;
## the scan limit (500 repeats, a legal stream of 128 scans); the picture after each scan;
## cuts at 40 places of every progressive fixture, decoded fresh, after the same picture
## and after another progressive picture (bit-identical); a one-block picture cut at every
## byte of every scan (the half-read block is not kept); a restart marker out of order;
## every byte of four streams changed; 100 tiles through one decoder without allocating;
## the limits.
##
## Seen to fail (each by breaking the decoder, running this file, restoring it): the
## +128 level shift of one IDCT output changed to +127 ("rgb differs by 3"); the
## restart check accepting any restart marker ("restart out of order" returned
## jsOk); the Adobe inversion left out of the CMYK to RGB conversion ("rgb differs
## by 208"); the check for reading past the data removed (a cut stream returned
## jsOk); the sample limit removed from the frame header (the 65535 x 65535 stream
## was accepted); 2:1 chroma upsampling replaced by an empty row ("stored differs");
## the width test of the triangle filter taken out (the fixtures of width 1 to 4
## differ); the guarded upsampling taken out (good MCUs next to cut ones differ);
## the check for a scanned component taken out (500 rescans were decoded, 0.8 s);
## the all-ones check of a Huffman table taken out; the output sample limit taken out.
## Progressive, later: the restore of the half-read block made unconditional cannot be
## seen to fail (a block inside an end-of-band run reads no bits, so it never fails: the
## guard is defensive); with no restore, or no copy for refinement blocks inside a run, the
## one-block cut test fails; the end-of-image requirement, the DC requirement, the flag and
## the `maxScans` option each broken fail their tests. Removing the scan limit lets
## the 101st scan through when the caller allows only 100.
## Progressive, the same way: the clearing of the coefficient store taken out (a cut
## stream depended on the old picture); the correction bits of the nonzero coefficients not
## counted as passed ("jsDamaged" on a valid stream); the restoring of the half-read block
## taken out (the one-block cut kept part of the scan); the scan limit taken out (128 scans
## decoded); the check that a first scan was not sent before, the check that a refinement
## follows the bit above, the Se = 0 rule of DC scans, the one-component rule of AC scans,
## the Al = Ah - 1 rule, the Ah and Al limit and the Se limit, each taken out (the refusal
## of its case became jsDamaged or jsOk); the zero-run symbol made 15 long ("stored differs
## by 26"); the extra bits of an end-of-band run left out; the quantisation table taken from
## the wrong slot ("stored differs by 120").
##
## Stopping the peek at SOF missed the moved Adobe segment. Parsing post-SOF
## tables stopped the peek before Adobe, and forwarding a post-SOF error
## refused a cut segment. Removing the length checks caused bounds errors or
## let JFIF through after a bad segment. Keeping the walk going after SOS
## lost the first scan, and keeping it going after an error hid a bad table.
## Accepting a second SOF replaced the first frame.
## Letting later scans update Adobe, JFIF or the reported restart interval
## made decode disagree with peek. Ignoring a later DRI during decoding
## accepted a scan that lacked the restart markers it required.
##
## Under AddressSanitizer, assigning `(r, _) = decodeFull(...)` in the restart
## tests leaked the returned buffers on Nim 2.4.2. Access the result field directly.
##
## Run it also with `-d:jpegChecked`, which turns the compiler's overflow and bounds
## checks back on in the procs that otherwise run without them, and with `-d:danger`
## and `-d:release`: `nim c -r [-d:jpegChecked|-d:release|-d:danger] tests/tjpegread.nim`.

import std/[os, strutils, times, sequtils]
import nimJPEGio

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  Guard = 64

proc readBytes(path: string): seq[byte] =
  let s = readFile(path)
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc fixture(name: string): seq[byte] =
  readBytes(Dir / name & ".jpg")

type Lcg = object
  s: uint64

proc next(r: var Lcg): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int(r.s shr 33)

proc decode(
    data: openArray[byte],
    opts: JpegOptions,
    size: int,
    tables = JpegTables(),
    useTables = false,
): (JpegResult, seq[byte]) =
  ## Decodes into a buffer of `size` bytes with a guard behind it.
  var mem = newSeq[byte](size + Guard)
  for i in size ..< mem.len:
    mem[i] = 0xA5
  var res: JpegResult
  if useTables:
    res = decodeJpeg(data, tables, mem.toOpenArray(0, size - 1), opts)
  else:
    res = decodeJpeg(data, mem.toOpenArray(0, size - 1), opts)
  for i in size ..< mem.len:
    doAssert mem[i] == 0xA5, "wrote past the buffer"
  doAssert res.written <= size
  mem.setLen(size)
  result = (res, mem)

proc decodeFull(data: openArray[byte], opts: JpegOptions): (JpegResult, seq[byte]) =
  let pk = peekJpeg(data)
  doAssert pk.status == jsOk, $pk.status
  result = decode(data, opts, outputSize(pk.info, opts.output))

proc maxDiff(a, b: openArray[byte]): int =
  doAssert a.len == b.len, "lengths " & $a.len & " and " & $b.len
  for i in 0 ..< a.len:
    result = max(result, abs(int(a[i]) - int(b[i])))

type Fix = object
  name: string
  w, h, comps: int
  colour: string
  hasRgb: bool

proc fixtures(): seq[Fix] =
  for line in lines(Dir / "index.txt"):
    let f = line.split(' ')
    result.add Fix(
      name: f[0],
      w: parseInt(f[1]),
      h: parseInt(f[2]),
      comps: parseInt(f[3]),
      colour: f[4],
      hasRgb: f[5] == "1",
    )

proc colourOf(s: string): JpegColour =
  case s
  of "grey": jcGrey
  of "ycbcr": jcYCbCr
  of "rgb": jcRgb
  of "cmyk": jcCmyk
  else: jcYcck

proc be16(d: openArray[byte], p: int): int =
  (int(d[p]) shl 8) or int(d[p + 1])

proc segments(d: openArray[byte]): seq[(int, int, int)] =
  ## (marker, start, end) of each header segment up to and including the SOS.
  var p = 2
  while p + 4 <= d.len and d[p] == 0xFF:
    let m = int(d[p + 1])
    let e = p + 2 + be16(d, p + 2)
    result.add (m, p, e)
    p = e
    if m == 0xDA:
      break

proc splitTables(d: openArray[byte]): (seq[byte], seq[byte]) =
  ## A tables-only stream and the image stream without DQT and DHT.
  var tabs = @[0xFF'u8, 0xD8]
  var img = @[0xFF'u8, 0xD8]
  var last = 2
  for (m, s, e) in segments(d):
    if m == 0xDB or m == 0xC4:
      tabs.add d[s ..< e]
    else:
      img.add d[s ..< e]
    last = e
  tabs.add [0xFF'u8, 0xD9]
  img.add d[last ..< d.len]
  result = (tabs, img)

proc dropSegment(d: openArray[byte], marker: int): seq[byte] =
  result = @[0xFF'u8, 0xD8]
  var last = 2
  for (m, s, e) in segments(d):
    if m != marker:
      result.add d[s ..< e]
    last = e
  result.add d[last ..< d.len]

proc headerSegment(d: openArray[byte], marker: int): seq[byte] =
  for (m, s, e) in segments(d):
    if m == marker:
      return @d[s ..< e]
  doAssert false, "missing header segment " & toHex(marker, 2)

proc sofAt(d: openArray[byte]): int =
  for (m, s, _) in segments(d):
    if m >= 0xC0 and m <= 0xC2:
      return s
  result = -1

proc sosAt(d: openArray[byte]): int =
  for (m, s, _) in segments(d):
    if m == 0xDA:
      return s
  result = -1

proc isProgressive(name: string): bool =
  name.startsWith("progressive") or name.startsWith("enc_prog")

type Scan = object
  start, hdrEnd, stop: int
    ## the SOS marker, the first entropy-coded byte, the next marker

proc scanSpans(d: openArray[byte]): seq[Scan] =
  ## Every scan of a stream: from its SOS marker to the marker that follows its data.
  var p = 2
  while p + 4 <= d.len:
    if d[p] != 0xFF:
      break
    let m = int(d[p + 1])
    if m == 0xD9:
      break
    let e = p + 2 + be16(d, p + 2)
    if m == 0xDA:
      var q = e
      while q + 1 < d.len and
          not (
            d[q] == 0xFF and d[q + 1] != 0 and
            not (d[q + 1] >= 0xD0 and d[q + 1] <= 0xD7) and d[q + 1] != 0xFF
          )
      :
        inc q
      result.add Scan(start: p, hdrEnd: e, stop: min(q, d.len))
      p = q
    else:
      p = e

proc replaceScanHeader(d: openArray[byte], n: int, body: openArray[byte]): seq[byte] =
  ## The stream with the header of scan `n` replaced by one with this body (from the
  ## component count on).
  let sp = scanSpans(d)
  result = @d[0 ..< sp[n].start]
  result.add [0xFF'u8, 0xDA, byte((body.len + 2) shr 8), byte((body.len + 2) and 255)]
  result.add body
  result.add d[sp[n].hdrEnd ..< d.len]

proc scanBody(d: openArray[byte], n: int): seq[byte] =
  let sp = scanSpans(d)
  @d[sp[n].start + 4 ..< sp[n].hdrEnd]

proc upToScan(d: openArray[byte], n: int): seq[byte] =
  ## The stream with only its first `n` scans, closed by an end of image.
  let sp = scanSpans(d)
  result = @d[0 ..< (if n < sp.len: sp[n].start else: sp[^1].stop)]
  result.add [0xFF'u8, 0xD9]

proc meanDiff(a, b: openArray[byte]): float =
  var t = 0
  for i in 0 ..< a.len:
    t += abs(int(a[i]) - int(b[i]))
  result = t / a.len

proc testPeekMarkers() =
  block peek_markers_after_frame:
    for (name, marker) in [
      ("ycck_32x24_q90", 0xEE),
      ("enc_cmyk_jfif_24x16", 0xE0),
      ("enc_rst_fill_48x24", 0xDD),
    ]:
      let d = fixture(name)
      let moved = headerSegment(d, marker)
      let bare = dropSegment(d, marker)
      let sof = sofAt(bare)
      let frameEnd = sof + 2 + be16(bare, sof + 2)
      let (full, pixels) = decodeFull(d, JpegOptions(output: joRgb))
      doAssert full.ok, name
      for spacer in [newSeq[byte](), @[0'u8], @[0xFF'u8, 0xFF]]:
        let stream = bare[0 ..< frameEnd] & spacer & moved & bare[frameEnd ..< bare.len]
        let p = peekJpeg(stream)
        let (r, buf) = decodeFull(stream, JpegOptions(output: joRgb))
        doAssert r == full and buf == pixels, name & ": moved marker changed the decode"
        doAssert p.info == r.info, name & ": peek missed a marker after SOF"
        doAssert p.mcusTotal == r.mcusTotal, name

  block peek_tables_and_comment:
    let d = fixture("ycck_32x24_q90")
    let bare = dropSegment(d, 0xEE)
    let sof = sofAt(bare)
    let frameEnd = sof + 2 + be16(bare, sof + 2)
    let adobe = headerSegment(d, 0xEE)
    let comment = @[0xFF'u8, 0xFE, 0, 4, 0xFF, 0xDA]
    let (full, pixels) = decodeFull(d, JpegOptions())
    doAssert full.ok
    let stream =
      bare[0 ..< frameEnd] & headerSegment(d, 0xDB) & headerSegment(d, 0xC4) & comment &
      adobe & bare[frameEnd ..< bare.len]
    let (r, buf) = decodeFull(stream, JpegOptions())
    doAssert r == full and buf == pixels
    doAssert peekJpeg(stream).info == r.info, "peek missed Adobe after tables and COM"
    for marker in [0xC4'u8, 0xDB]:
      let badTable = @[0xFF'u8, marker, 0, 3, 0xFF]
      let bad = bare[0 ..< frameEnd] & badTable & adobe
      let p = peekJpeg(bad)
      doAssert p.ok and p.info == full.info,
        "peek parsed the " & toHex(marker, 2) & " table"
      doAssert decode(bad, JpegOptions(), 32 * 24 * 4)[0].status == jsBadTable
      let beforeFrame = bare[0 ..< sof] & badTable & bare[sof ..< bare.len]
      doAssert peekJpeg(beforeFrame).status == jsBadTable

proc testPeekCutFrame() =
  block peek_keeps_accepted_frame:
    let d = fixture("ycck_32x24_q90")
    let bare = dropSegment(d, 0xEE)
    let sof = sofAt(bare)
    let frameEnd = sof + 2 + be16(bare, sof + 2)
    let prefix = bare[0 ..< frameEnd] & headerSegment(d, 0xEE)
    let frame = peekJpeg(d)
    let other = fixture("ycc444_7x5_q75")
    let jfif = headerSegment(other, 0xE0)
    for (tail, status, name) in [
      (newSeq[byte](), jsNoScan, "end after SOF"),
      (@[0xFF'u8, 0xFF], jsNoScan, "cut fill bytes"),
      (@[0xFF'u8, 0xD9] & jfif, jsNoScan, "EOI"),
      (@[0xFF'u8, 0xFE, 0], jsTruncated, "cut segment length"),
      (@[0xFF'u8, 0xDD, 0, 4, 0], jsTruncated, "cut segment body"),
      (@[0xFF'u8, 0xFE, 0, 1] & jfif, jsBadMarker, "short segment length"),
      (@[0xFF'u8, 0xDD, 0, 2] & jfif, jsBadMarker, "bad DRI length"),
      (@[0xFF'u8, 0xD8] & jfif, jsBadMarker, "unexpected SOI"),
      (headerSegment(other, 0xC0) & jfif, jsBadFrame, "second SOF"),
    ]:
      let stream = prefix & tail
      let p = peekJpeg(stream)
      doAssert p == frame, name & ": peek changed the accepted frame"
      doAssert decode(stream, JpegOptions(), 32 * 24 * 4)[0].status == status, name
    doAssert peekJpeg(prefix & @[0xFF'u8, 0xDA, 0, 2] & jfif) == frame,
      "peek read a marker beyond SOS"
    doAssert peekJpeg(prefix, JpegOptions(maxWidth: 31)).status == jsTooLarge
    var badFrame = prefix
    badFrame[sof + 4] = 12
    doAssert peekJpeg(badFrame).status == jsPrecision

proc testFirstScanInfo() =
  block decode_reports_first_scan_markers:
    let jfif = headerSegment(fixture("ycc444_7x5_q75"), 0xE0)
    let adobeRgb = headerSegment(fixture("cmyk_17x9_q50"), 0xEE)
    let adobeYcck = headerSegment(fixture("ycck_32x24_q90"), 0xEE)
    let restart = @[0xFF'u8, 0xDD, 0, 4, 0, 100]
    let opts = JpegOptions(output: joRgb)
    var dec: JpegDecoder
    for (name, adobe) in [
      ("progressive_64x48", adobeRgb),
      ("enc_420_nonint_35x19", adobeRgb),
      ("progressive_cmyk_32x24", adobeYcck),
    ]:
      let d = dropSegment(dropSegment(fixture(name), 0xE0), 0xEE)
      let (full, pixels) = decodeFull(d, opts)
      doAssert full.ok and not full.info.jfif and not full.info.adobe, name
      let at = scanSpans(d)[0].stop
      for (marker, segment) in [("Adobe", adobe), ("JFIF", jfif), ("DRI", restart)]:
        let stream = d[0 ..< at] & segment & d[at ..< d.len]
        let p = peekJpeg(stream)
        let (r, buf) = decodeFull(stream, opts)
        doAssert r.info == p.info, name & ": decode reported a late " & marker
        doAssert r == full and buf == pixels,
          name & ": " & marker & " changed the decode"

        let (tableStream, image) = splitTables(stream)
        var tables: JpegTables
        doAssert readJpegTables(tableStream, tables) == jsOk
        let (shared, sharedPixels) =
          decode(image, opts, pixels.len, tables, useTables = true)
        doAssert shared == r and sharedPixels == pixels, name
        var dst = newSeq[byte](pixels.len)
        doAssert decodeJpeg(dec, stream, dst, opts) == r and dst == pixels, name
        doAssert decodeJpeg(dec, image, tables, dst, opts) == r and dst == pixels, name

  block late_dri_governs_next_scan:
    for name in ["progressive_64x48", "enc_420_nonint_35x19"]:
      let d = fixture(name)
      let at = scanSpans(d)[0].stop
      # The next scan has several MCUs and carries no restart markers.
      let restartEach = @[0xFF'u8, 0xDD, 0, 4, 0, 1]
      let stream = d[0 ..< at] & restartEach & d[at ..< d.len]
      let r = decodeFull(stream, JpegOptions())[0]
      doAssert r.status == jsDamaged, name & ": late DRI did not govern the next scan"
      doAssert r.info.restartInterval == 0, name & ": decode reported a late DRI"

proc main*() =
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

  # ---------------------------------------------------------------- refusals

  proc patched(d: openArray[byte], at: int, v: byte): seq[byte] =
    result = @d
    result[at] = v

  testPeekMarkers()
  testPeekCutFrame()

  testFirstScanInfo()

  block refusals:
    let base = fixture("ycc420_64x48_q75")
    let sof = sofAt(base)
    doAssert sof > 0
    proc status(d: openArray[byte], opts = JpegOptions()): JpegStatus =
      let (r, _) = decode(d, opts, 64 * 48 * 3)
      doAssert r.written == 0 or r.status in {jsOk, jsDamaged, jsTruncated}
      result = r.status

    doAssert status([]) == jsNotJpeg
    doAssert status([0x47'u8, 0x49, 0x46, 0x38, 0x39, 0x61]) == jsNotJpeg
    doAssert status(base.toOpenArray(0, 1)) == jsNoFrame
    doAssert status([0xFF'u8, 0xD8, 0xFF, 0xD9]) == jsNoFrame
    # frame kinds (the SOF marker byte)
    # a baseline scan header (Ss 0, Se 63) is not a progressive one
    doAssert status(patched(base, sof + 1, 0xC2)) == jsBadScan
    for (m, s) in [
      (0xC3, jsLossless),
      (0xCB, jsLossless),
      (0xC9, jsArithmetic),
      (0xCA, jsArithmetic),
      (0xC5, jsHierarchical),
      (0xC6, jsHierarchical),
      (0xC7, jsHierarchical),
      (0xCD, jsHierarchical),
      (0xCE, jsHierarchical),
      (0xCF, jsHierarchical),
      (0xC8, jsBadMarker),
    ]:
      doAssert status(patched(base, sof + 1, byte(m))) == s, "SOF " & toHex(m, 2)
    doAssert peekJpeg(patched(base, sof + 1, 0xC2)).info.progressive
    doAssert peekJpeg(patched(base, sof + 1, 0xC2)).status == jsOk
    doAssert peekJpeg(patched(base, sof + 1, 0xC9)).status == jsArithmetic
    # precision, sizes, components, sampling (the frame body starts at sof + 4)
    doAssert status(patched(base, sof + 4, 12)) == jsPrecision
    doAssert status(patched(base, sof + 4, 16)) == jsPrecision
    doAssert status(patched(base, sof + 4, 0)) == jsPrecision
    var z = patched(base, sof + 5, 0)
    z[sof + 6] = 0
    doAssert status(z) == jsDnl
    z = patched(base, sof + 7, 0)
    z[sof + 8] = 0
    doAssert status(z) == jsBadFrame
    doAssert status(patched(base, sof + 9, 2)) == jsComponents
    doAssert status(patched(base, sof + 9, 0)) == jsComponents
    doAssert status(patched(base, sof + 9, 5)) == jsComponents
    doAssert status(patched(base, sof + 11, 0x05)) == jsBadSampling
      # 0 x 5 for the first component
    doAssert status(patched(base, sof + 11, 0x50)) == jsBadSampling
    doAssert status(patched(base, sof + 11, 0x00)) == jsBadSampling
    doAssert status(patched(base, sof + 14, 0x15)) == jsBadSampling
    doAssert status(patched(base, sof + 12, 2)) == jsMissingTable
      # quantisation table 2 is never defined
    doAssert status(patched(base, sof + 12, 4)) == jsBadFrame
    doAssert status(patched(base, sof + 13, 1)) == jsBadFrame # a repeated component id
    # a frame header whose length does not match its component count
    var longer = @base
    longer.insert(0'u8, sof + 20)
    longer[sof + 3] = longer[sof + 3] + 1
    doAssert status(longer) == jsBadFrame
    # a DNL marker
    var dnl = @base
    dnl[sosAt(base) + 1] = 0xDC
    doAssert status(dnl) == jsDnl
    # a second SOI, a reserved marker
    var soi = @base
    soi[sosAt(base) + 1] = 0xD8
    doAssert status(soi) == jsBadMarker
    var res = @base
    res[sosAt(base) + 1] = 0x05
    doAssert status(res) == jsBadMarker
    # a scan before the frame
    let noFrame = dropSegment(base, 0xC0)
    doAssert status(noFrame) == jsNoFrame
    # a stream with a frame and no scan
    let noScan = base[0 ..< sosAt(base)] & @[0xFF'u8, 0xD9]
    doAssert status(noScan) == jsNoScan
    # a scan header: a component that is not in the frame, a repeated one, a short list
    let sos = sosAt(base)
    doAssert status(patched(base, sos + 5, 9)) == jsBadScan
    doAssert status(patched(base, sos + 7, 1)) == jsBadScan
    doAssert status(patched(base, sos + 4, 4)) == jsBadScan
    doAssert status(patched(base, sos + 4, 0)) == jsBadScan
    doAssert status(patched(base, sos + 6, 0x40)) == jsBadScan # Huffman table 4
    doAssert status(patched(base, sos + 6, 0x20)) == jsMissingTable
      # table 2 never defined
    # missing tables
    doAssert status(dropSegment(base, 0xC4)) == jsMissingTable
    doAssert status(dropSegment(base, 0xDB)) == jsMissingTable
    # colour model and output that do not fit
    doAssert status(base, JpegOptions(colour: jcCmyk)) == jsBadColour
    doAssert status(base, JpegOptions(colour: jcGrey)) == jsBadColour
    doAssert status(base, JpegOptions(output: joCmyk)) == jsBadColour
    doAssert status(fixture("grey_7x5_q75"), JpegOptions(colour: jcYCbCr)) == jsBadColour
    doAssert status(fixture("cmyk_17x9_q50"), JpegOptions(colour: jcRgb)) == jsBadColour
    # a buffer too small, with nothing written
    let (small, mem) = decode(base, JpegOptions(), 64 * 48 * 3 - 1)
    doAssert small.status == jsBufferSize and small.written == 0
    for b in mem:
      doAssert b == 0
    # a bad DHT inside the image, over-subscribed
    var dht = @base
    for (m, s, e) in segments(base):
      if m == 0xC4:
        dht[s + 5] = 3
        break
    doAssert status(dht) in {jsBadTable}
    doAssert describe(jsBadTable).len > 0

  block caps:
    let base = fixture("ycc444_17x33_q75")
    let sof = sofAt(base)
    var big = @base
    big[sof + 5] = 0xFF
    big[sof + 6] = 0xFF
    big[sof + 7] = 0xFF
    big[sof + 8] = 0xFF
    # 65535 x 65535: refused at the header by the default limits, with no allocation
    doAssert peekJpeg(big).status == jsTooLarge
    doAssert decode(big, JpegOptions(), 100)[0].status == jsTooLarge
    # a caller who allows it still gets no allocation: the buffer is too small
    let huge = JpegOptions(maxSamples: 1 shl 40)
    let (r, _) = decode(big, huge, 100)
    doAssert r.status == jsBufferSize and r.written == 0
    # width, height and sample limits of the caller
    doAssert peekJpeg(base, JpegOptions(maxWidth: 16)).status == jsTooLarge
    doAssert peekJpeg(base, JpegOptions(maxHeight: 32)).status == jsTooLarge
    doAssert peekJpeg(base, JpegOptions(maxSamples: 17 * 33 * 3 - 1)).status ==
      jsTooLarge
    doAssert peekJpeg(
      base, JpegOptions(maxWidth: 17, maxHeight: 33, maxSamples: 17 * 33 * 3)
    ).status == jsOk
    doAssert decode(base, JpegOptions(maxSamples: 10), 17 * 33 * 3)[0].status ==
      jsTooLarge
    # a 1 x 1 picture with 4 x 4 sampling under a tiny sample limit still decodes
    let tiny = fixture("ycc420_1x1_q75")
    doAssert decode(tiny, JpegOptions(maxSamples: 3), 3)[0].ok
    # 65535 x 1 at 4 x 4 sampling: the output fits, the padded planes do not
    var thin = @base
    for i, v in [0, 1, 0xFF, 0xFF]:
      thin[sof + 5 + i] = byte(v)
    for i in 0 ..< 3:
      thin[sof + 11 + 3 * i] = 0x44
    let narrow = JpegOptions(maxSamples: 1 shl 18)
    doAssert peekJpeg(thin, narrow).status == jsTooLarge, "peek skips the plane cap"
    doAssert decode(thin, narrow, 65535 * 3)[0].status == jsTooLarge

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

  # ---------------------------------------------------------------- damage and partial pictures

  block partial_picture:
    # 4:4:4, 8 x 6 MCUs: the MCUs before a cut equal the full decode, the rest is the fill
    let d = fixture("ycc444_64x48_q75")
    let (full, fb) = decodeFull(d, JpegOptions())
    doAssert full.ok
    var seenPartial = 0
    for fill in [byte(0), 0x55]:
      for cut in countup(sosAt(d) + 20, d.len - 3, 37):
        let (r, buf) = decodeFull(d.toOpenArray(0, cut - 1), JpegOptions(fill: fill))
        doAssert r.status == jsTruncated, $cut & ": " & $r.status
        doAssert r.written == 64 * 48 * 3 and r.mcusTotal == 48
        if r.mcus > 0 and r.mcus < 48:
          inc seenPartial
        for m in 0 ..< 48:
          let mx = m mod 8
          let my = m div 8
          for y in 0 ..< 8:
            for x in 0 ..< 8:
              for c in 0 ..< 3:
                let i = ((my * 8 + y) * 64 + mx * 8 + x) * 3 + c
                if m < r.mcus:
                  doAssert buf[i] == fb[i], "good MCU differs"
                else:
                  doAssert buf[i] == fill, "bad MCU not filled"
    doAssert seenPartial > 20
    # a damaged byte in the middle: damaged or ok, valid picture either way
    var dm = d
    dm[d.len div 2] = dm[d.len div 2] xor 0xFF
    let r = decodeFull(dm, JpegOptions())[0]
    doAssert r.status in {jsOk, jsDamaged, jsTruncated} and r.written > 0
    # damage right at the start of the scan data
    var early = d
    let ds = sosAt(d) + 2 + be16(d, sosAt(d) + 2)
    early[ds] = 0xFF
    early[ds + 1] = 0xDA # a marker inside the data
    let (r2, b2) = decodeFull(early, JpegOptions(fill: 7))
    doAssert r2.status == jsDamaged and r2.mcus == 0 and r2.written == 64 * 48 * 3
    for b in b2:
      doAssert b == 7

  block restarts:
    let d = fixture("enc_rst_fill_48x24")
      # 6 MCUs, an interval of 2, fill bytes before markers
    let ss = sosAt(d)
    var marks: seq[int]
    for i in ss + 10 ..< d.len - 1:
      if d[i] == 0xFF and d[i + 1] >= 0xD0 and d[i + 1] <= 0xD7:
        marks.add i + 1
    doAssert marks.len == 2, $marks.len
    # out of order: the second marker where the first belongs
    var o = d
    o[marks[0]] = 0xD1
    var r = decodeFull(o, JpegOptions())[0]
    doAssert r.status == jsDamaged and r.mcus == 2, $r.status & " " & $r.mcus
    o = d
    o[marks[1]] = 0xD0
    r = decodeFull(o, JpegOptions())[0]
    doAssert r.status == jsDamaged and r.mcus == 4
    # a marker that is not a restart marker, and a missing one
    o = d
    o[marks[0]] = 0xE1
    r = decodeFull(o, JpegOptions())[0]
    doAssert r.status == jsDamaged and r.mcus == 2
    o = d
    o = o[0 ..< marks[0] - 1] & o[marks[0] + 1 ..< o.len]
    r = decodeFull(o, JpegOptions())[0]
    doAssert r.status != jsOk and r.written > 0
    # an interval of 3 set by a changed DRI: the markers come at the wrong places
    var dri = d
    for (m, s, e) in segments(d):
      if m == 0xDD:
        dri[s + 5] = 3
    r = decodeFull(dri, JpegOptions())[0]
    doAssert r.status != jsOk

  # ---------------------------------------------------------------- hostile input

  block cut_at_every_byte:
    for name in [
      "ycc420_17x33_q75", "grey_7x5_q75", "enc_420_nonint_35x19", "cmyk_17x9_q50",
      "enc_rst_fill_48x24",
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let size = outputSize(pk.info, joStored)
      var partial = 0
      for n in 0 .. d.len:
        let (r, _) = decode(d.toOpenArray(0, n - 1), JpegOptions(), size)
        if r.status == jsOk:
          doAssert r.mcus == r.mcusTotal
        if r.written > 0:
          doAssert r.written == size
          if r.mcus < r.mcusTotal:
            inc partial
        let p = peekJpeg(d.toOpenArray(0, n - 1))
        doAssert p.status in {jsOk, jsNotJpeg, jsTruncated, jsNoFrame}, $p.status
      doAssert partial > 0, name

  block every_single_byte_change:
    # every one of the 255 other values at every byte of the smallest file, ten
    # well-chosen values (limits, one bit and one step off) at every byte of two more
    for name in ["grey_7x5_q75", "ycc420_7x5_q75", "enc_h4_sampling_41x9"]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let size = outputSize(pk.info, joStored)
      var m = d
      var count = 0
      for i in 0 ..< d.len:
        let was = d[i]
        for k in 0 .. 255:
          let v =
            if name == "grey_7x5_q75":
              byte(k)
            else:
              case k
              of 0:
                0'u8
              of 1:
                1
              of 2:
                0x7F
              of 3:
                0x80
              of 4:
                0xFE
              of 5:
                0xFF
              of 6:
                was xor 1
              of 7:
                was xor 0x80
              of 8:
                was + 1
              of 9:
                was - 1
              else:
                was
          if v != was and (name == "grey_7x5_q75" or k < 10):
            m[i] = v
            let (r, _) = decode(m, JpegOptions(maxSamples: 1 shl 16), size)
            if r.status == jsOk:
              doAssert r.mcus == r.mcusTotal
            inc count
        m[i] = was
      doAssert count > 3000

  block random_splices:
    var names: seq[seq[byte]]
    for f in fixtures():
      if f.w * f.h <= 64 * 48:
        names.add fixture(f.name)
    var rng = Lcg(s: 12345)
    for iter in 0 ..< 1500:
      let a = names[rng.next() mod names.len]
      let b = names[rng.next() mod names.len]
      var s = a[0 ..< rng.next() mod (a.len + 1)]
      let from2 = rng.next() mod (b.len + 1)
      s.add b[from2 ..< min(b.len, from2 + rng.next() mod (b.len + 1))]
      if rng.next() mod 3 == 0 and s.len > 0:
        s[rng.next() mod s.len] = byte(rng.next() and 255)
      let (r, _) = decode(s, JpegOptions(maxSamples: 1 shl 20), 64 * 48 * 4)
      if r.status == jsOk:
        doAssert r.mcus == r.mcusTotal
      let p = peekJpeg(s, JpegOptions(maxSamples: 1 shl 20))
      doAssert p.status != jsOk or p.info.width > 0

  block random_bytes_after_header:
    # garbage entropy data behind a good header: never a crash, always a valid picture
    var rng = Lcg(s: 99)
    for name in ["ycc420_64x48_q75", "ycc444_64x48_q30", "grey_64x48_q75"]:
      let d = fixture(name)
      let ds = sosAt(d) + 2 + be16(d, sosAt(d) + 2)
      let size = outputSize(peekJpeg(d).info, joStored)
      for iter in 0 ..< 100:
        var g = d
        for i in ds ..< g.len:
          g[i] = byte(rng.next() and 255)
        let (r, _) = decode(g, JpegOptions(fill: 9), size)
        doAssert r.status in {jsOk, jsDamaged, jsTruncated}
        doAssert r.written == size

  block unusual_and_edge:
    # a stream ending right after the last MCU, without the EOI marker, is whole
    let d = fixture("ycc420_64x48_q75")
    let r = decodeFull(d[0 ..< d.len - 2], JpegOptions())[0]
    doAssert r.ok
    # trailing bytes after EOI are ignored
    let r2 = decodeFull(d & @[1'u8, 2, 3, 0xFF, 0xD8], JpegOptions())[0]
    doAssert r2.ok
    # an APP and a COM segment of 60000 bytes are skipped
    var pad = @[0xFF'u8, 0xFE, 0xEA, 0x62] & newSeq[byte](0xEA62 - 2)
    let withPad = d[0 ..< 2] & pad & d[2 ..< d.len]
    doAssert decodeFull(withPad, JpegOptions())[0].ok
    # an output buffer larger than needed: only the picture is written
    let (r3, buf) = decode(d, JpegOptions(), 64 * 48 * 3 + 100)
    doAssert r3.ok and r3.written == 64 * 48 * 3
    doAssert buf.len == 64 * 48 * 3 + 100
  block narrow_chroma:
    # chroma 1 to 5 samples wide: libjpeg uses the triangle filter only above 2
    # samples (the fixtures ycc42?_Nx19_q96 are those of width 1..5)
    var n = 0
    for f in fixtures():
      if f.name.endsWith("x19_q96"):
        inc n
    doAssert n == 10

  block caps_and_output:
    # a stream of a few bytes that claims 16384 x 16384: refused at the frame header
    # by the default limits, in far less than a millisecond of work
    let claim = @[
      0xFF'u8, 0xD8, 0xFF, 0xC0, 0, 11, 8, 0x40, 0, 0x40, 0, 1, 1, 0x11, 0, 0xFF, 0xD9
    ]
    let t0 = epochTime()
    for i in 0 ..< 1000:
      doAssert peekJpeg(claim).status == jsTooLarge
      var tiny: array[16, byte]
      doAssert decodeJpeg(claim, tiny).status == jsTooLarge
    doAssert epochTime() - t0 < 0.5
    # the output counts against the limit too: grey 7 x 5 is 35 samples, as RGBA 140
    let grey = fixture("grey_7x5_q75")
    doAssert decode(grey, JpegOptions(maxSamples: 100), 35)[0].ok
    for o in [joRgb, joRgba]:
      let (r, _) = decode(grey, JpegOptions(maxSamples: 100, output: o), 7 * 5 * 4)
      doAssert r.status == jsTooLarge and r.written == 0, $o
    doAssert decode(grey, JpegOptions(maxSamples: 140, output: joRgba), 140)[0].ok
    doAssert JpegOptions().maxSamples == 1 shl 26

  block inverted_option:
    let cm = fixture("cmyk_17x9_q50")
    let bare = dropSegment(cm, 0xEE)
    let want = JpegOptions(output: joRgb)
    let (_, auto) = decodeFull(cm, want)
    let (_, no) = decodeFull(cm, JpegOptions(output: joRgb, inverted: jiNo))
    let (_, yes) = decodeFull(bare, JpegOptions(output: joRgb, inverted: jiYes))
    let (_, bareAuto) = decodeFull(bare, want)
    doAssert no == bareAuto and yes == auto and no != auto
    doAssert peekJpeg(cm).info.inverted and not peekJpeg(bare).info.inverted
    # the same on the grey output
    doAssert decodeFull(cm, JpegOptions(output: joGrey, inverted: jiNo))[1] !=
      decodeFull(cm, JpegOptions(output: joGrey))[1]

  block four_components_rule:
    let cm = fixture("cmyk_17x9_q50")
    var ad = -1
    for (m, s, e) in segments(cm):
      if m == 0xEE:
        ad = s + 4 + 11
    for (t, c) in [(0, jcCmyk), (1, jcYcck), (2, jcYcck), (7, jcYcck)]:
      doAssert peekJpeg(patched(cm, ad, byte(t))).info.colour == c, $t
    # JFIF with four components and no Adobe segment is CMYK, not inverted
    let j = peekJpeg(fixture("enc_cmyk_jfif_24x16")).info
    doAssert j.jfif and not j.adobe and j.colour == jcCmyk and not j.inverted

  block jfif_length:
    # the JFIF segment needs 14 bytes after its length, as in libjpeg
    let d = fixture("ycc444_7x5_q75")
    doAssert peekJpeg(d).info.jfif
    var short = @[
      0xFF'u8,
      0xD8,
      0xFF,
      0xE0,
      0,
      11,
      byte('J'),
      byte('F'),
      byte('I'),
      byte('F'),
      0,
      1,
      1,
      0,
      0,
    ]
    for (m, s, e) in segments(d):
      if m != 0xE0 and m != 0xD8:
        short.add d[s ..< e]
    short.add d[segments(d)[^1][2] ..< d.len]
    doAssert not peekJpeg(short).info.jfif

  block scanned_twice:
    # a component scanned again: refused, and quickly (500 repeats of one scan)
    let d = fixture("enc_420_nonint_35x19")
    var sos: seq[int]
    for i in 0 ..< d.len - 1:
      if d[i] == 0xFF and d[i + 1] == 0xDA:
        sos.add i
    doAssert sos.len == 3
    var rep = d[0 ..< sos[1]]
    for i in 0 ..< 500:
      rep.add d[sos[0] ..< sos[1]]
    rep.add [0xFF'u8, 0xD9]
    let t0 = epochTime()
    let r = decodeFull(rep, JpegOptions())[0]
    doAssert r.status == jsBadScan and r.written > 0, $r.status
    doAssert epochTime() - t0 < 0.5

  block all_ones_code:
    # a table whose longest code would be all ones is refused, as libjpeg does
    proc dht(counts: openArray[int]): seq[byte] =
      var n = 0
      for c in counts:
        n += c
      result = @[0xFF'u8, 0xD8, 0xFF, 0xC4, 0, byte(2 + 1 + 16 + n), 0x00]
      for i in 0 ..< 16:
        result.add(
          if i < counts.len:
            byte(counts[i])
          else:
            0'u8
        )
      for i in 0 ..< n:
        result.add byte(i)
      result.add [0xFF'u8, 0xD9]

    var t = JpegTables()
    doAssert readJpegTables(dht([2]), t) == jsBadTable # codes 0 and 1: 1 is all ones
    doAssert readJpegTables(dht([1]), t) == jsOk
    doAssert readJpegTables(dht([0, 3]), t) == jsOk # 00 01 10
    doAssert readJpegTables(dht([0, 4]), t) == jsBadTable # 00 01 10 11
    doAssert readJpegTables(dht([1, 1]), t) == jsOk # 0 10
    doAssert readJpegTables(dht([1, 2]), t) == jsBadTable # 0 10 11
    doAssert readJpegTables(dht([1, 0, 1]), t) == jsOk

  block fringe_next_to_bad_mcus:
    # 4:2:0 and 4:2:2 streams cut at many places: luma of every good MCU equals the
    # full decode; so does chroma wherever the MCU's neighbours are good as well
    # (the triangle filter looks one sample into the next MCU); next to a bad MCU the
    # chroma is that of the picture edge, never that of an empty plane
    for (name, mw, mh) in [
      ("ycc420_64x48_q75", 16, 16),
      ("ycc422_64x48_q75", 16, 8),
      ("ycc420_17x33_q75", 16, 16),
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let w = pk.info.width
      let h = pk.info.height
      let mx = (w + mw - 1) div mw
      let my = (h + mh - 1) div mh
      let (full, fb) = decodeFull(d, JpegOptions())
      doAssert full.ok
      var cuts = 0
      for cut in countup(sosAt(d) + 30, d.len - 3, 11):
        let (r, buf) = decodeFull(d.toOpenArray(0, cut - 1), JpegOptions(fill: 0x55))
        if r.mcus > 0 and r.mcus < r.mcusTotal:
          inc cuts
          for y in 0 ..< h:
            for x in 0 ..< w:
              let m = (y div mh) * mx + x div mw
              if m < r.mcus:
                var inner = true
                for dy in -1 .. 1:
                  for dx in -1 .. 1:
                    let ny = y div mh + dy
                    let nx = x div mw + dx
                    if ny >= 0 and ny < my and nx >= 0 and nx < mx and
                        ny * mx + nx >= r.mcus:
                      inner = false
                for c in 0 ..< 3:
                  let i = (y * w + x) * 3 + c
                  if c == 0 or inner:
                    doAssert buf[i] == fb[i],
                      name & ": good MCU differs at " & $(x, y, c, r.mcus, inner)
      doAssert cuts > 5, name

  block fill_alpha:
    let d = fixture("ycc444_64x48_q75")
    let (full, fb) =
      decodeFull(d.toOpenArray(0, d.len div 2), JpegOptions(output: joRgba))
    doAssert full.status == jsTruncated and full.mcus > 0 and full.mcus < 48
    for (fa, label) in [(byte(0), "default"), (byte(77), "stated")]:
      let (r, b) = decodeFull(
        d.toOpenArray(0, d.len div 2),
        JpegOptions(output: joRgba, fill: 9, fillAlpha: fa),
      )
      var bad = 0
      for m in r.mcus ..< 48:
        let x = (m mod 8) * 8
        let y = (m div 8) * 8
        let i = (y * 64 + x) * 4
        doAssert b[i] == 9 and b[i + 1] == 9 and b[i + 2] == 9 and b[i + 3] == fa, label
        inc bad
      doAssert bad > 0
      doAssert b[3] == 255 or r.mcus == 0
    doAssert fb.len == 64 * 48 * 4

  block decoder_reuse:
    # 100 tiles of one size through one JpegDecoder: the first allocates, the rest do not,
    # and every result equals that of a fresh decoder
    let names = [
      "ycc444_64x48_q75", "ycc420_64x48_q75", "ycc422_64x48_q75", "grey_64x48_q75",
      "ycc420_64x48_rst2", "rgb_64x48_q95",
    ]
    var dec: JpegDecoder
    var mem = newSeq[byte](64 * 48 * 4)
    template allocs(): int =
      cast[tuple[allocs, deallocs: int]](getAllocStats()).allocs

    for nm in names:
      let d = fixture(nm)
      # warm: the largest output first
      doAssert decodeJpeg(dec, d, mem, JpegOptions(output: joRgba)).ok
    var tilesData: seq[seq[byte]]
    for nm in names:
      tilesData.add fixture(nm)
    let before = allocs()
    for i in 0 ..< 100:
      let r =
        decodeJpeg(dec, tilesData[i mod names.len], mem, JpegOptions(output: joRgba))
      doAssert r.ok
    doAssert allocs() - before == 0, "allocations: " & $(allocs() - before)
    for nm in names:
      let d = fixture(nm)
      var a = newSeq[byte](64 * 48 * 4)
      var b = newSeq[byte](64 * 48 * 4)
      doAssert decodeJpeg(dec, d, a, JpegOptions(output: joRgba)).ok
      doAssert decodeJpeg(d, b, JpegOptions(output: joRgba)).ok
      doAssert a == b, nm
    # a decoder that failed once decodes the next picture
    doAssert decodeJpeg(dec, [0xFF'u8, 0xD8], mem).status == jsNoFrame
    doAssert decodeJpeg(dec, tilesData[0], mem).ok

  block cut_stream_contract:
    # A good MCU never depends on what was not decoded: the same cut stream decoded by a
    # fresh decoder, by one that held the full picture before, and by one that held a
    # noise picture gives bit-identical output (the bad MCUs are the fill in all three).
    let noise = fixture("ycc444_64x48_q30")
    var cases = 0
    for f in fixtures():
      block per_fixture:
        let d = fixture(f.name)
        let o = JpegOptions(output: joStored, fill: 0x55)
        let size = f.w * f.h * f.comps
        let first = sosAt(d) + 10
        let last = d.len - 3
        var dirtyFull: JpegDecoder
        var dirtyNoise: JpegDecoder
        var mem = newSeq[byte](max(size, 64 * 48 * 3))
        doAssert decodeJpeg(dirtyFull, d, mem, o).ok
        for k in 0 ..< 24:
          let cut = first + (last - first) * k div 23
          let (r0, b0) = decode(d.toOpenArray(0, cut - 1), o, size)
          var b1 = newSeq[byte](size)
          var b2 = newSeq[byte](size)
          var mem2 = newSeq[byte](64 * 48 * 3)
          doAssert decodeJpeg(dirtyNoise, noise, mem2, JpegOptions()).ok
          let r1 = decodeJpeg(dirtyFull, d.toOpenArray(0, cut - 1), b1, o)
          let r2 = decodeJpeg(dirtyNoise, d.toOpenArray(0, cut - 1), b2, o)
          doAssert r0.status == r1.status and r0.mcus == r1.mcus and r0.mcus == r2.mcus
          doAssert b1 == b0, f.name & ": cut " & $cut & " depends on the old planes"
          doAssert b2 == b0,
            f.name & ": cut " & $cut & " depends on noise in the planes"
          inc cases
    doAssert cases > 1000

  block peek_agrees_with_decode:
    # peek applies the limits decode applies: no jsOk for an output that decode refuses
    let grey = fixture("grey_7x5_q75")
    var g = grey
    let sof = sofAt(g)
    g[sof + 5] = 0x20 # 8192 x 8192: 2^26 samples, at the default limit
    g[sof + 6] = 0
    g[sof + 7] = 0x20
    g[sof + 8] = 0
    doAssert peekJpeg(g).status == jsOk
    doAssert peekJpeg(g, JpegOptions(output: joRgb)).status == jsTooLarge
    doAssert peekJpeg(g, JpegOptions(output: joRgba)).status == jsTooLarge
    var c = fixture("ycc444_7x5_q75")
    let s2 = sofAt(c) # 4096 x 5461 colour
    c[s2 + 5] = 0x15
    c[s2 + 6] = 0x55
    c[s2 + 7] = 0x10
    c[s2 + 8] = 0
    doAssert peekJpeg(c).status == jsOk
    doAssert peekJpeg(c, JpegOptions(output: joRgb)).status == jsOk
    doAssert peekJpeg(c, JpegOptions(output: joRgba)).status == jsTooLarge
    doAssert decode(c, JpegOptions(output: joRgba), 100)[0].status == jsTooLarge
    # the colour model and output are checked as well
    doAssert peekJpeg(fixture("ycc444_7x5_q75"), JpegOptions(output: joCmyk)).status ==
      jsBadColour
    doAssert peekJpeg(fixture("ycc444_7x5_q75"), JpegOptions(colour: jcCmyk)).status ==
      jsBadColour

  block limits_at_the_extremes:
    # a sample limit of high(int): no overflow, the picture decodes; a frame of
    # 65535 x 65535 is then refused only for want of a buffer
    let d = fixture("ycc420_17x33_q75")
    doAssert decode(d, JpegOptions(maxSamples: high(int)), 17 * 33 * 3)[0].ok
    doAssert peekJpeg(d, JpegOptions(maxSamples: high(int))).status == jsOk
    var big = d
    let sof = sofAt(big)
    for i in 5 .. 8:
      big[sof + i] = 0xFF
    let (r, _) = decode(big, JpegOptions(maxSamples: high(int)), 100)
    doAssert r.status == jsBufferSize and r.written == 0

  block refused_size_is_reported:
    # a frame refused for its size says what it claimed
    let claim = @[
      0xFF'u8, 0xD8, 0xFF, 0xC0, 0, 11, 8, 0x40, 0, 0x30, 0, 1, 1, 0x11, 0, 0xFF, 0xD9
    ]
    let p = peekJpeg(claim)
    doAssert p.status == jsTooLarge and p.info.width == 0x3000 and
      p.info.height == 0x4000 and p.info.components == 1
    var tiny: array[8, byte]
    let r = decodeJpeg(claim, tiny)
    doAssert r.status == jsTooLarge and r.info.width == 0x3000 and
      r.info.height == 0x4000

  # ---------------------------------------------------------------- progressive

  block progressive_scan_script_rules:
    # Each rule of a progressive script, broken in one scan of a valid stream: the scan is
    # refused (`jsBadScan`), what the scans before it gave is decoded as it would be
    # without the rest, and nothing after it is read.
    let d = fixture("enc_prog_default_444_17x33")
    let sp = scanSpans(d)
    doAssert sp.len == 10
    let size = 17 * 33 * 3
    proc refused(bad: seq[byte], at: int, what: string) =
      let (r, b) = decode(bad, JpegOptions(), size)
      doAssert r.status == jsBadScan, what & ": " & $r.status
      if at == 0:
        doAssert r.written == 0, what
      else:
        let (r2, b2) = decode(upToScan(d, at), JpegOptions(), size)
        doAssert r2.status == jsOk and b == b2, what & ": picture before the bad scan"

    proc withTail(n: int, ss, se, ahal: byte): seq[byte] =
      var body = scanBody(d, n)
      body[^3] = ss
      body[^2] = se
      body[^1] = ahal
      replaceScanHeader(d, n, body)

    # scan 0: DC, all components, Al 1. scan 1: Y AC 1..5 Al 2. scan 5: Y 1..63 Ah 2 Al 1
    refused(withTail(0, 0, 0, 0x10), 0, "refinement before the first scan")
    refused(withTail(0, 0, 0, 0x21), 0, "Ah 2 after nothing")
    refused(withTail(0, 0, 0, 0x0E), 0, "Al 14")
    refused(withTail(0, 0, 0, 0xE0), 0, "Ah 14")
    refused(withTail(0, 0, 5, 0x01), 0, "DC scan with Se 5")
    refused(withTail(1, 1, 0, 0x02), 1, "Se below Ss")
    refused(withTail(1, 1, 64, 0x02), 1, "Se 64")
    refused(withTail(1, 64, 64, 0x02), 1, "Ss 64")
    refused(withTail(4, 3, 63, 0x02), 4, "overlapping bands (3..5 sent in scan 1)")
    refused(withTail(5, 1, 63, 0x20), 5, "Ah 2 with Al 0")
    refused(withTail(5, 1, 63, 0x10), 5, "Ah 1 while the bit sent was 2")
    refused(withTail(5, 1, 63, 0x32), 5, "Ah 3 with Al 2")
    refused(withTail(5, 1, 63, 0x01), 5, "a refinement that is a first scan again")
    # the same scan twice
    var dup = d[0 ..< sp[1].stop]
    dup.add d[sp[0].start ..< sp[1].stop]
    dup.add d[sp[1].stop ..< d.len]
    let (rd, _) = decode(dup, JpegOptions(), size)
    doAssert rd.status == jsBadScan
    # an AC scan of two components; a component that is not in the frame; a repeated one
    var two = scanBody(d, 1)
    two = @[2'u8, 1, 0x00, 2, 0x11] & two[^3 ..< two.len]
    refused(replaceScanHeader(d, 1, two), 1, "an AC scan of two components")
    refused(
      replaceScanHeader(d, 1, @[1'u8, 9, 0x00, 1, 5, 0x02]), 1, "unknown component"
    )
    refused(
      replaceScanHeader(d, 0, @[3'u8, 1, 0, 1, 0, 3, 0, 0, 0, 0x01]),
      0,
      "repeated component",
    )
    # a scan header of the wrong length, and zero components
    refused(replaceScanHeader(d, 1, @[1'u8, 1, 0, 1, 5]), 1, "short header")
    refused(replaceScanHeader(d, 1, @[0'u8, 1, 5, 0x02]), 1, "no component")
    # an AC scan before the DC scan decodes (the blocks are not decoded without their DC)
    # a Huffman table that the scan needs and the stream never defined
    let (tabs, img) = splitTables(d)
    doAssert decode(img, JpegOptions(), size)[0].status == jsMissingTable
    var t = JpegTables()
    doAssert readJpegTables(tabs, t) == jsOk
    let (rt, bt) = decode(img, JpegOptions(), size, t, true)
    doAssert rt.ok, $rt.status
    doAssert bt == decode(d, JpegOptions(), size)[1]

  block progressive_scan_bounds:
    # a scan sent again (500 times) and a legal script of 128 scans: both end at the rule
    let d = fixture("enc_prog_default_444_17x33")
    let sp = scanSpans(d)
    var rep = d[0 ..< sp[1].stop]
    for i in 0 ..< 500:
      rep.add d[sp[1].start ..< sp[1].stop]
    rep.add [0xFF'u8, 0xD9]
    let t0 = epochTime()
    let (r, _) = decode(rep, JpegOptions(), 17 * 33 * 3)
    doAssert r.status == jsBadScan and r.written > 0, $r.status
    doAssert epochTime() - t0 < 0.5
    doAssert MaxProgressiveScans == 500 and JpegOptions().maxScans == 500
    let many = readBytes(Dir / "enc_prog_many_scans_8x8.jpg")
    doAssert scanSpans(many).len == 128
    # at the default the 128 scans are legal and complete
    let (rm, bm) = decode(many, JpegOptions(), 64)
    doAssert rm.ok and not rm.info.incomplete
    # lowered to 100: scan 100 is accepted, 101 refused; the picture is that of 100 scans
    let low = JpegOptions(maxScans: 100)
    let (rl, bl) = decode(many, low, 64)
    doAssert rl.status == jsBadScan and rl.written == 64
    let (r100, b100) = decode(upToScan(many, 100), low, 64)
    doAssert r100.ok and r100.info.incomplete and b100 == bl
    let (r101, b101) = decode(upToScan(many, 101), low, 64)
    doAssert r101.status == jsBadScan and b101 == bl
    doAssert decode(many, JpegOptions(maxScans: 0), 64)[0].status == jsBadScan
    # a legal stream of 896 scans (every bit of every coefficient apart): 500 at the default
    let deep = readBytes(Dir / "enc_prog_deep_scans_8x8.jpg")
    doAssert scanSpans(deep).len == 896
    let t1 = epochTime()
    let (rd, bd) = decode(deep, JpegOptions(), 64)
    doAssert rd.status == jsBadScan and rd.written == 64 and epochTime() - t1 < 0.5
    let (r500, b500) = decode(upToScan(deep, 500), JpegOptions(), 64)
    doAssert r500.ok and r500.info.incomplete and b500 == bd
    doAssert decode(upToScan(deep, 501), JpegOptions(), 64)[0].status == jsBadScan
    # raised, the whole stream decodes, completely
    let (rall, _) = decode(deep, JpegOptions(maxScans: 900), 64)
    doAssert rall.ok and not rall.info.incomplete

  block progressive_picture_grows_scan_by_scan:
    # cut after each scan: the picture is complete from the DC scan on (ok, flagged incomplete
    # until the last scan) and the error against the final picture does not grow
    for name in [
      "progressive_64x48", "enc_prog_default_420_35x19", "enc_prog_deep3_444_24x16"
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let size = outputSize(pk.info, joStored)
      let (full, fb) = decode(d, JpegOptions(), size)
      doAssert full.ok
      let n = scanSpans(d).len
      var last = 1.0e9
      var dcDone = 0
      for k in 1 .. n:
        let (r, b) = decode(upToScan(d, k), JpegOptions(), size)
        doAssert r.ok and r.info.incomplete == (k < n), name
        if k == n:
          doAssert b == fb, name
        if r.mcus == r.mcusTotal:
          inc dcDone
          let e = meanDiff(b, fb)
          doAssert e <= last + 0.5,
            name & ": scan " & $k & " is worse than the one before"
          last = e
      doAssert dcDone >= n - 1, name

  block progressive_cut_streams:
    # a progressive stream cut anywhere: the whole picture area is written; a fresh decoder, one
    # that held a noisy progressive picture and one that held the same picture give the same bytes
    var cases = 0
    var dirtyNoise: JpegDecoder
    var mem = newSeq[byte](64 * 48 * 3)
    doAssert decodeJpeg(dirtyNoise, fixture("progressive_64x48"), mem).ok
    for f in fixtures():
      if isProgressive(f.name):
        let d = fixture(f.name)
        let o = JpegOptions(output: joStored, fill: 0x55)
        let size = f.w * f.h * f.comps
        var dirtySame: JpegDecoder
        var tmp = newSeq[byte](size)
        doAssert decodeJpeg(dirtySame, d, tmp, o).ok
        let first = scanSpans(d)[0].start + 6
        let last = d.len - 3
        for k in 0 ..< 40:
          let cut = first + (last - first) * k div 39
          let (r0, b0) = decode(d.toOpenArray(0, cut - 1), o, size)
          doAssert r0.status in {jsTruncated, jsDamaged, jsNoScan, jsMissingTable},
            $r0.status
          var b1 = newSeq[byte](size)
          var b2 = newSeq[byte](size)
          let r1 = decodeJpeg(dirtySame, d.toOpenArray(0, cut - 1), b1, o)
          let r2 = decodeJpeg(dirtyNoise, d.toOpenArray(0, cut - 1), b2, o)
          doAssert r0.status == r1.status and r0.status == r2.status and
            r0.mcus == r1.mcus and r0.mcus == r2.mcus
          doAssert b1 == b0,
            f.name & ": cut " & $cut & " depends on the old coefficients"
          doAssert b2 == b0,
            f.name & ": cut " & $cut & " depends on another picture's coefficients"
          inc cases
    doAssert cases > 1500

  block progressive_cut_block_keeps_earlier_scans:
    # a one-block picture cut inside the data of any scan, at any byte: the block is as the
    # scans before that one left it (the half-decoded block is not kept)
    let d = fixture("enc_prog_grey_8x8")
    let sp = scanSpans(d)
    doAssert sp.len == 6
    for n in 1 ..< sp.len:
      let (_, before) = decode(upToScan(d, n), JpegOptions(), 64)
      var cuts = 0
      for cut in sp[n].hdrEnd ..< sp[n].stop:
        var c = d[0 ..< cut]
        c.add [0xFF'u8, 0xD9]
        let (r, b) = decode(c, JpegOptions(), 64)
        doAssert r.status == jsTruncated, $r.status
        doAssert b == before, "scan " & $n & " cut at " & $cut
        inc cuts
      doAssert cuts > 0 or n == 5 # DC refinement: a bit or none

  block progressive_incomplete_scripts:
    let d = fixture("enc_prog_default_420_35x19")
    let sp = scanSpans(d)
    let size = 35 * 19 * 3
    # complete: ok, not flagged
    let (rf, _) = decode(d, JpegOptions(), size)
    doAssert rf.ok and not rf.info.incomplete
    # whole scans then the end of image, the DC sent: ok, flagged
    for k in 1 ..< sp.len:
      let (r, _) = decode(upToScan(d, k), JpegOptions(), size)
      doAssert r.ok and r.info.incomplete and r.mcus == r.mcusTotal, $k
    # a script that never sends the high bands at all (DC scan then end)
    doAssert decode(upToScan(d, 1), JpegOptions(), size)[0].ok
    # cut inside a scan, with or without an end of image after it: truncated
    for k in 1 ..< sp.len:
      let mid = (sp[k].hdrEnd + sp[k].stop) div 2
      doAssert decode(d[0 ..< mid], JpegOptions(), size)[0].status == jsTruncated, $k
      doAssert decode(d[0 ..< mid] & @[0xFF'u8, 0xD9], JpegOptions(), size)[0].status ==
        jsTruncated, $k
    # whole scans but no end of image: truncated
    for k in 1 ..< sp.len:
      let (r, _) = decode(d[0 ..< sp[k - 1].stop], JpegOptions(), size)
      doAssert r.status == jsTruncated and r.info.incomplete, $k
    # the end of image after the DC scan of only some components: the rest has no DC
    let nonint = fixture("enc_prog_nosa_420_35x19")
    let sn = scanSpans(nonint)
    doAssert sn[0].stop > 0
    # scans of one component only (the DC scan comes first for all, so drop it)
    var noDc = nonint[0 ..< sn[0].start]
    noDc.add nonint[sn[0].stop ..< sn[^1].stop]
    noDc.add [0xFF'u8, 0xD9]
    let (rn, _) = decode(noDc, JpegOptions(), size)
    doAssert rn.status == jsTruncated and rn.mcus == 0, $rn.status
    # a peek never says incomplete
    doAssert not peekJpeg(d).info.incomplete

  block progressive_cut_blocks_are_whole:
    # a grey picture cut at every byte of every scan: each 8x8 block is either as the scans
    # before this one left it or as this scan leaves it, and the blocks that are finished
    # come first (a block that the cut falls inside is not kept half done; a block inside an
    # end-of-band run is not disturbed)
    for name in [
      "enc_prog_bands_grey_96x40", "enc_prog_bands_rst_grey_96x40",
      "enc_prog_grey_h2v2_20x20",
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d).info
      let w = pk.width
      let h = pk.height
      let sp = scanSpans(d)
      for n in 1 ..< sp.len:
        let (ra, a) = decode(upToScan(d, n), JpegOptions(), w * h)
        let (rb, b) = decode(upToScan(d, n + 1), JpegOptions(), w * h)
        doAssert ra.ok and rb.ok
        for cut in sp[n].hdrEnd ..< sp[n].stop:
          let (r, p) = decode(d[0 ..< cut] & @[0xFF'u8, 0xD9], JpegOptions(), w * h)
          doAssert r.status == jsTruncated or r.ok, $r.status
          var seenOld = false
          for by in 0 ..< (h + 7) div 8:
            for bx in 0 ..< (w + 7) div 8:
              var eqA = true
              var eqB = true
              for y in by * 8 ..< min(h, by * 8 + 8):
                for x in bx * 8 ..< min(w, bx * 8 + 8):
                  eqA = eqA and p[y * w + x] == a[y * w + x]
                  eqB = eqB and p[y * w + x] == b[y * w + x]
              doAssert eqA or eqB,
                name & ": scan " & $n & " cut " & $cut & " block " & $(bx, by)
              if eqA and not eqB:
                seenOld = true
              elif eqB and not eqA:
                doAssert not seenOld,
                  name & ": scan " & $n & " cut " & $cut & " block " & $(bx, by)

  block progressive_restart_out_of_order:
    let d = fixture("enc_prog_rst_nosa_420_32x24")
    var p = scanSpans(d)[1].hdrEnd
    var seen = false
    while p + 1 < d.len and not seen:
      if d[p] == 0xFF and d[p + 1] >= 0xD0 and d[p + 1] <= 0xD7:
        seen = true
      else:
        inc p
    doAssert seen
    var bad = d
    bad[p + 1] = 0xD0 + ((d[p + 1] - 0xD0 + 3) and 7)
    let (r, _) = decode(bad, JpegOptions(), 32 * 24 * 3)
    doAssert r.status == jsDamaged and r.written > 0, $r.status

  block progressive_hostile_bytes:
    # every byte of small progressive streams set to a few other values, and spliced: no
    # exception, nothing written outside the buffer (`decode` checks the guard)
    var rnd = Lcg(s: 77)
    var decoded = 0
    for (name, size) in [
      ("progressive_grey_7x5", 35),
      ("enc_prog_420_5x7", 105),
      ("enc_prog_bands_grey_96x40", 96 * 40),
      ("enc_prog_default_444_17x33", 17 * 33 * 3),
    ]:
      let d = fixture(name)
      let step = max(1, d.len div 700)
      for i in countup(0, d.len - 1, step):
        for v in [0'u8, 0xFF, d[i] xor 0x55, byte(rnd.next() and 255)]:
          var m = d
          m[i] = v
          discard decode(m, JpegOptions(), size)
          inc decoded
      for i in 0 ..< 150:
        var m = d
        let a = rnd.next() mod d.len
        let b = rnd.next() mod d.len
        for j in 0 ..< 8:
          if a + j < m.len:
            m[a + j] = d[(b + j) mod d.len]
        discard decode(m, JpegOptions(), size)
        inc decoded
    doAssert decoded > 3000

  block progressive_decoder_reuse:
    # 100 progressive tiles through one decoder: no allocation after the first, the same bytes
    # as a fresh decoder, also after a sequential picture and after a larger progressive one
    let names = [
      "progressive_64x48", "progressive_420_64x48_rst2", "progressive_grey_64x48",
      "progressive_grey_64x48_rst3", "ycc420_64x48_q75",
    ]
    var dec: JpegDecoder
    var mem = newSeq[byte](64 * 48 * 4)
    template allocs(): int =
      cast[tuple[allocs, deallocs: int]](getAllocStats()).allocs

    var data: seq[seq[byte]]
    for nm in names:
      data.add fixture(nm)
      doAssert decodeJpeg(dec, data[^1], mem, JpegOptions(output: joRgba)).ok
    let before = allocs()
    for i in 0 ..< 100:
      doAssert decodeJpeg(dec, data[i mod names.len], mem, JpegOptions(output: joRgba)).ok
    doAssert allocs() - before == 0, "allocations: " & $(allocs() - before)
    for (nm, dt) in zip(names, data):
      var a = newSeq[byte](64 * 48 * 4)
      var b = newSeq[byte](64 * 48 * 4)
      doAssert decodeJpeg(dec, dt, a, JpegOptions(output: joRgba)).ok
      doAssert decodeJpeg(dt, b, JpegOptions(output: joRgba)).ok
      doAssert a == b, nm

  block progressive_limits:
    # the coefficient store is counted like the planes: a claim above the sample limit is
    # refused at the frame header, and a claim within it allocates nothing unless the caller
    # offers a buffer for the whole picture
    var big = fixture("progressive_grey_64x48")
    let sof = sofAt(big)
    big[sof + 5] = 0x20 # 8192 x 8192 grey
    big[sof + 6] = 0
    big[sof + 7] = 0x20
    big[sof + 8] = 0
    doAssert peekJpeg(big).status == jsOk and peekJpeg(big).info.progressive
    doAssert decode(big, JpegOptions(maxSamples: 1 shl 20), 100)[0].status == jsTooLarge
    let m0 = getTotalMem()
    doAssert decode(big, JpegOptions(), 100)[0].status == jsBufferSize
    doAssert getTotalMem() - m0 < 1 shl 20
    # 16384 x 16384: above the default limit
    big[sof + 5] = 0x40
    big[sof + 7] = 0x40
    doAssert decode(big, JpegOptions(), 100)[0].status == jsTooLarge
    # the same claim in a small stream, decoded into a buffer that fits: the work is the
    # picture's (here 8192 x 8192 grey), not the stream's; it ends truncated
    var claim = fixture("progressive_grey_64x48")
    claim[sof + 5] = 0x04 # 1024 x 1024
    claim[sof + 6] = 0
    claim[sof + 7] = 0x04
    claim[sof + 8] = 0
    let t0 = epochTime()
    let (rc, _) = decode(claim, JpegOptions(), 1024 * 1024)
    doAssert rc.status in {jsTruncated, jsDamaged} and epochTime() - t0 < 1.0,
      $rc.status

  echo "tjpegread: ok"

when isMainModule:
  main()
