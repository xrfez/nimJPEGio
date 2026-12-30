## Refusals each by their status; a header claiming 65535 x 65535, bad sampling,
## over-subscribed tables, a padded plane size over its cap (seen to fail with the cap
## tested only by the decode: "peek skips the plane cap"), a missing table.
## Seen to fail (each by breaking the decoder, running this file, restoring it): the
## sample limit removed from the frame header (the 65535 x 65535 stream
## was accepted; a colour file read as grey, whose output fits, was accepted too).
## Stopping the peek at SOF missed the moved Adobe segment. Parsing post-SOF
## tables stopped the peek before Adobe, and forwarding a post-SOF error
## refused a cut segment. Removing the length checks caused bounds errors or
## let JFIF through after a bad segment. Keeping the walk going after SOS
## lost the first scan, and keeping it going after an error hid a bad table.
## Accepting a second SOF replaced the first frame.
## Letting later scans update Adobe, JFIF or the reported restart interval
## made decode disagree with peek. Ignoring a later DRI during decoding
## accepted a scan that lacked the restart markers it required.
## Seen to fail with format detection disconnected, the signature length and
## byte checks removed, or the SOI, empty, RIFF, WEBP, ftyp, brand, whitespace,
## BOM, markup or 20-byte checks disabled. Ignoring SOF55 or bypassing the peek
## and decode dispatch broke the refusal checks.
## Taking SOF55 for JPEG-LS beside a JPEG frame changed the pixels of the fixtures,
## and naming HEIC for any `mif1` file or HTML for any `<` gave wrong names. The
## limits of the compatible brands (box, data, byte 64) each have their own case.
## Adding format text to every status failed the message check.
## Run it also with `-d:jpegChecked`, which turns the compiler's overflow and bounds
## checks back on in the procs that otherwise run without them, and with `-d:danger`
## and `-d:release`: `nim c -r [-d:jpegChecked|-d:release|-d:danger] tests/tjpegreadrefusals.nim`.

import std/[os, strutils, tempfiles]
import nimJPEGio
import utils/jpegread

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
    let (full, pixels) = decodeFull(d, Stored)
    doAssert full.ok
    let stream =
      bare[0 ..< frameEnd] & headerSegment(d, 0xDB) & headerSegment(d, 0xC4) & comment &
      adobe & bare[frameEnd ..< bare.len]
    let (r, buf) = decodeFull(stream, Stored)
    doAssert r == full and buf == pixels
    doAssert peekJpeg(stream).info == r.info, "peek missed Adobe after tables and COM"
    for marker in [0xC4'u8, 0xDB]:
      let badTable = @[0xFF'u8, marker, 0, 3, 0xFF]
      let bad = bare[0 ..< frameEnd] & badTable & adobe
      let p = peekJpeg(bad)
      doAssert p.ok and p.info == full.info,
        "peek parsed the " & toHex(marker, 2) & " table"
      doAssert decode(bad, Stored, 32 * 24 * 4)[0].status == jsBadTable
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
      doAssert decode(stream, Stored, 32 * 24 * 4)[0].status == status, name
    doAssert peekJpeg(prefix & @[0xFF'u8, 0xDA, 0, 2] & jfif) == frame,
      "peek read a marker beyond SOS"
    doAssert peekJpeg(prefix, JpegOptions(output: joStored, maxWidth: 31)).status ==
      jsTooLarge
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
      let r = decodeFull(stream, Stored)[0]
      doAssert r.status == jsDamaged, name & ": late DRI did not govern the next scan"
      doAssert r.info.restartInterval == 0, name & ": decode reported a late DRI"

proc caps() =
  let base = fixture("ycc444_17x33_q75")
  let sof = sofAt(base)
  var big = @base
  big[sof + 5] = 0xFF
  big[sof + 6] = 0xFF
  big[sof + 7] = 0xFF
  big[sof + 8] = 0xFF
  # 65535 x 65535: refused at the header by the default limits, with no allocation
  doAssert peekJpeg(big).status == jsTooLarge
  doAssert decode(big, Stored, 100)[0].status == jsTooLarge
  # a caller who allows it still gets no allocation: the buffer is too small
  let huge = JpegOptions(output: joStored, maxSamples: 1 shl 40)
  let (r, _) = decode(big, huge, 100)
  doAssert r.status == jsBufferSize and r.written == 0
  # width, height and sample limits of the caller
  doAssert peekJpeg(base, JpegOptions(output: joStored, maxWidth: 16)).status ==
    jsTooLarge
  doAssert peekJpeg(base, JpegOptions(output: joStored, maxHeight: 32)).status ==
    jsTooLarge
  doAssert peekJpeg(base, JpegOptions(output: joStored, maxSamples: 17 * 33 * 3 - 1)).status ==
    jsTooLarge
  # a colour file read as grey: the output fits the limit, the source does not
  doAssert peekJpeg(base, JpegOptions(output: joGrey, maxSamples: 17 * 33)).status ==
    jsTooLarge
  doAssert peekJpeg(
    base,
    JpegOptions(output: joStored, maxWidth: 17, maxHeight: 33, maxSamples: 17 * 33 * 3),
  ).status == jsOk
  doAssert decode(base, JpegOptions(output: joStored, maxSamples: 10), 17 * 33 * 3)[0].status ==
    jsTooLarge
  # a 1 x 1 picture with 4 x 4 sampling under a tiny sample limit still decodes
  let tiny = fixture("ycc420_1x1_q75")
  doAssert decode(tiny, JpegOptions(output: joStored, maxSamples: 3), 3)[0].ok
  # 65535 x 1 at 4 x 4 sampling: the output fits, the padded planes do not
  var thin = @base
  for i, v in [0, 1, 0xFF, 0xFF]:
    thin[sof + 5 + i] = byte(v)
  for i in 0 ..< 3:
    thin[sof + 11 + 3 * i] = 0x44
  let narrow = JpegOptions(output: joStored, maxSamples: 1 shl 18)
  doAssert peekJpeg(thin, narrow).status == jsTooLarge, "peek skips the plane cap"
  doAssert decode(thin, narrow, 65535 * 3)[0].status == jsTooLarge

proc status(d: openArray[byte], opts = Stored): JpegStatus =
  let (r, _) = decode(d, opts, 64 * 48 * 3)
  doAssert r.written == 0 or r.status in {jsOk, jsDamaged, jsTruncated}
  result = r.status

proc frameRefusals(base: seq[byte]) =
  let sof = sofAt(base)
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
  doAssert status(patched(base, sof + 9, 2)) == jsBadFrame # two, in the length of three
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

proc scanRefusals(base: seq[byte]) =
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
  doAssert status(patched(base, sos + 6, 0x20)) == jsMissingTable # table 2 never defined
  # missing quantisation table
  doAssert status(dropSegment(base, 0xDB)) == jsMissingTable

proc outputRefusals(base: seq[byte]) =
  # colour model and output that do not fit
  doAssert status(base, JpegOptions(output: joStored, colour: jcCmyk)) == jsBadColour
  doAssert status(base, JpegOptions(output: joStored, colour: jcGrey)) == jsBadColour
  doAssert status(base, JpegOptions(output: joCmyk)) == jsBadColour
  doAssert status(
    fixture("grey_7x5_q75"), JpegOptions(output: joStored, colour: jcYCbCr)
  ) == jsBadColour
  doAssert status(
    fixture("cmyk_17x9_q50"), JpegOptions(output: joStored, colour: jcRgb)
  ) == jsBadColour
  # a buffer too small, with nothing written
  let (small, mem) = decode(base, Stored, 64 * 48 * 3 - 1)
  doAssert small.status == jsBufferSize and small.written == 0
  for b in mem:
    doAssert b == 0

proc tableRefusals(base: seq[byte]) =
  # a bad DHT inside the image, over-subscribed
  var dht = @base
  for (m, s, e) in segments(base):
    if m == 0xC4:
      dht[s + 5] = 3
      break
  doAssert status(dht) in {jsBadTable}
  doAssert describe(jsBadTable).len > 0

proc checkRefusedFormat(data, path: string, format: JpegFormat, suffix: string) =
  let message = "not a JPEG stream" & suffix
  template bytes(): untyped =
    data.toOpenArrayByte(0, data.high)

  template check(outcome: JpegResult, label: string) =
    let r = outcome
    doAssert r.status == jsNotJpeg, label & " status: " & $r.status
    doAssert r.info.format == format, label & " format: " & $r.info.format
    doAssert describe(r) == message, label & " message: " & describe(r)

  check(peekJpeg(data), "peek")
  var dst = [0'u8]
  check(decodeJpeg(bytes, dst), "decode")
  var rows: JpegRows
  check(startRows(rows, bytes), "startRows")
  doAssert nextRows(rows, bytes, dst).status == jsRowState, "refused rows stay closed"
  writeFile(path, data)
  for (picture, label) in [(decodeJpeg(data), "picture"), (readJpeg(path), "file")]:
    doAssert picture.status == jsNotJpeg, label & " status: " & $picture.status
    doAssert picture.info.format == format, label & " format: " & $picture.info.format
    doAssert describe(picture) == message, label & " message: " & describe(picture)
    doAssert describe(upright(picture)) == message, label & " upright message"
  var tables: JpegTables
  var output = @[1'u8]
  doAssert readJpegTables(bytes, tables) == jsNotJpeg, "tables refusal: " & $format
  doAssert stripMetadata(bytes, output) == jsNotJpeg, "strip refusal: " & $format
  doAssert replaceMetadata(bytes, output, []) == jsNotJpeg,
    "replace refusal: " & $format
  doAssert readIccProfile(bytes, output) == jsNotJpeg, "ICC refusal: " & $format
  doAssert copySegments(bytes, output) == jsNotJpeg, "segments refusal: " & $format
  doAssert output == @[1'u8], "refusal changed destination"
  doAssert stripMetadata(path, path) == jsNotJpeg, "strip file refusal: " & $format
  doAssert replaceMetadata(path, path, []) == jsNotJpeg,
    "replace file refusal: " & $format
  doAssert readFile(path) == data, "refusal changed source file"

func fileType(mainBrand: string, brands: varargs[string]): string =
  ## An `ftyp` box with minor version 0.
  let rest = "ftyp" & mainBrand & "\0\0\0\0" & brands.join
  result = "\0\0\0" & char(4 + rest.len) & rest

proc brandRefusals(path: string) =
  ## Files whose main brand names no codec, so the compatible brands decide.
  proc check(data: string, format: JpegFormat) =
    checkRefusedFormat(
      data,
      path,
      format,
      if format == jfUnknown:
        ""
      else:
        ": this is " & $format,
    )

  check(fileType("mif1", "mif1", "avif", "miaf"), jfAvif)
  check(fileType("mif1", "miaf", "avif", "MA1B"), jfAvif)
  check(fileType("mif1", "mif1", "miaf", "heix"), jfHeic)
  check(fileType("msf1", "msf1", "hevc", "avis"), jfHeic)
  check(fileType("msf1", "msf1", "avis", "hevc"), jfAvif)
  check(fileType("mif1", "mif1", "miaf"), jfUnknown)
  check(fileType("mif1"), jfUnknown)
  check(fileType("isom", "avif"), jfUnknown)
  check(fileType("mif1", "xavi", "fxxx"), jfUnknown) # not on a brand's place
  check("\0\0\0\x14ftypmif1avifmiaf", jfUnknown) # a minor version, not a brand
  # Only whole brands inside the box count, and only those before byte 64.
  check(fileType("mif1", "miaf") & "avif", jfUnknown)
  check("\0\0\0\x17ftypmif1\0\0\0\0miafavif", jfUnknown)
  check("\0\0\0\0ftypmif1\0\0\0\0avif", jfUnknown)
  check("\xFF\xFF\xFF\xFFftypmif1\0\0\0\0miafavif", jfAvif)
  check("\0\1\0\0ftypmif1\0\0\0\0miafavif", jfAvif)
  check(fileType("mif1", "miaf".repeat(11), "avif"), jfAvif)
  check(fileType("mif1", "miaf".repeat(12), "avif"), jfUnknown)

proc formatRefusals() =
  const
    Ftyp = "\0\0\0\x14ftyp"
    Sof55 = "\xFF\xD8\xFF\xF7\0\x0B\x08\0\x01\0\x01\x01\x01\x11\0"
    Cases = [
      ("\x89PNG\r\n\x1A\n", jfPng, "PNG"),
      ("GIF87a", jfGif, "GIF"),
      ("GIF89a", jfGif, "GIF"),
      ("RIFF\x10\0\0\0WEBP", jfWebp, "WebP"),
      (Ftyp & "heic", jfHeic, "HEIC"),
      (Ftyp & "heix", jfHeic, "HEIC"),
      (Ftyp & "hevc", jfHeic, "HEIC"),
      (Ftyp & "hevx", jfHeic, "HEIC"),
      (Ftyp & "heim", jfHeic, "HEIC"),
      (Ftyp & "heis", jfHeic, "HEIC"),
      (Ftyp & "msf1\0\0\0\0heic", jfHeic, "HEIC"),
      (Ftyp & "avif", jfAvif, "AVIF"),
      (Ftyp & "avis", jfAvif, "AVIF"),
      (Ftyp & "mif1\0\0\0\0avif", jfAvif, "AVIF"),
      (Ftyp & "msf1\0\0\0\0avis", jfAvif, "AVIF"),
      ("\xFF\x0A", jfJpegXl, "JPEG XL"),
      ("\0\0\0\x0CJXL \r\n\x87\n", jfJpegXl, "JPEG XL"),
      ("\xFF\x4F\xFF\x51", jfJpeg2000, "JPEG 2000"),
      ("\0\0\0\x0CjP  \r\n\x87\n", jfJpeg2000, "JPEG 2000"),
      ("II\x2A\0", jfTiff, "TIFF"),
      ("MM\0\x2A", jfTiff, "TIFF"),
      ("II\x2B\0", jfTiff, "TIFF"),
      ("MM\0\x2B", jfTiff, "TIFF"),
      ("\t\r\n\xEF\xBB\xBF <h", jfHtml, "HTML or XML"),
      ("                  <h", jfHtml, "HTML or XML"),
      ("<A", jfHtml, "HTML or XML"),
      ("<!", jfHtml, "HTML or XML"),
      ("<?", jfHtml, "HTML or XML"),
      (Sof55, jfJpegLs, "JPEG-LS"),
    ]
  let dir = createTempDir("jpegformats", "")
  let path = dir / "picture.jpg"
  defer:
    removeDir(dir)
  for (data, format, name) in Cases:
    checkRefusedFormat(data, path, format, ": this is " & name)
    for n in 0 ..< data.len:
      let expected =
        if n == 0:
          jfEmpty
        elif format == jfJpegLs and n >= 2:
          jfJpeg
        else:
          jfUnknown
      let prefix = data[0 ..< n]
      doAssert peekJpeg(prefix).info.format == expected,
        name & " prefix of " & $n & " bytes"
  checkRefusedFormat("", path, jfEmpty, ": the data is empty")
  for data in [
    "noise",
    Ftyp & "isom",
    "\0\0\0\x14freeavif",
    "RIFF\0\0\0\0WAVE",
    "JUNK\0\0\0\0WEBP",
    repeat(' ', 19) & "<h",
    "<3 you",
    "< a",
    "</p>",
  ]:
    checkRefusedFormat(data, path, jfUnknown, "")
  doAssert describe(jsNotJpeg) == "not a JPEG stream", "status-only message"
  let limited = JpegResult(status: jsTooLarge, info: JpegInfo(format: jfPng))
  doAssert describe(limited) == describe(jsTooLarge), "message for another status"
  doAssert readJpeg(path, maxBytes = 1).info.format == jfUnknown,
    "oversized file format"
  doAssert JpegInfo().format == jfUnknown, "default format"

  brandRefusals(path)

  # Nothing that follows SOF55 but a JPEG frame before the first scan takes the name away,
  # and a complete ICC profile before it does not either.
  const
    Icc = "\xFF\xE2\0\x11ICC_PROFILE\0\x01\x01X"
    Sos = "\xFF\xDA\0\x08\x01\x01\0\0\0\0"
    Sof0 = "\xFF\xC0\0\x0B\x08\0\x01\0\x01\x01\x01\x11\0"
  checkRefusedFormat(
    Sof55[0 .. 1] & Icc & Sof55[2 ..^ 1], path, jfJpegLs, ": this is JPEG-LS"
  )
  for ending in [
    Sos,
    Sos & Sof0,
    "\xFF\xD9",
    "\xFF\xD9" & Sof0,
    "\xFF\xC4\0\x02" & Sos,
    "\xFF\xCC\0\x02" & Sos,
    "\xFF\xC8\0\x02" & Sof0,
    "\xFF\xFE\0",
  ]:
    checkRefusedFormat(Sof55 & ending, path, jfJpegLs, ": this is JPEG-LS")

type Outcome = object ## What the calls that read a stream make of it.
  peek, started: JpegResult
  picture: JpegPicture
  rows, icc, segments: seq[byte]
  iccStatus, segmentsStatus, tablesStatus: JpegStatus

proc outcome(data: seq[byte]): Outcome =
  result = Outcome(peek: peekJpeg(data), picture: decodeJpeg(data))
  result.iccStatus = readIccProfile(data, result.icc)
  result.segmentsStatus = copySegments(data, result.segments)
  var tables: JpegTables
  result.tablesStatus = readJpegTables(data, tables)
  var rows: JpegRows
  result.started = startRows(rows, data)
  if result.started.ok:
    result.rows = newSeq[byte](outputSize(result.started.info, JpegOptions()))
    discard nextRows(rows, data, result.rows)

proc skippedSof55() =
  ## An empty FF F7 segment in a JPEG is skipped wherever it stands: before the frame,
  ## after it and between scans. The metadata edits refuse it as any reserved marker.
  let skipped = @[0xFF'u8, 0xF7, 0, 2]
  var frames, gaps = 0
  for path in walkDirRec(Dir.parentDir):
    if path.endsWith(".jpg"):
      let
        data = readBytes(path)
        expected = outcome(data)
        sof = sofAt(data)
      var places = @[2]
      if sof >= 0:
        inc frames
        places.add [sof, sof + 2 + be16(data, sof + 2)]
        let scans = scanSpans(data)
        for i in 1 .. scans.high:
          inc gaps
          places.add scans[i - 1].stop
      for place in places:
        let
          label = path.extractFilename & " with FF F7 at " & $place
          stream = data[0 ..< place] & skipped & data[place .. ^1]
        doAssert outcome(stream) == expected, label
        var edited: seq[byte] = @[]
        doAssert stripMetadata(stream, edited) == jsBadMarker, label & ": strip"
        doAssert replaceMetadata(stream, edited, []) == jsBadMarker, label & ": replace"
        doAssert edited.len == 0, label & ": edited"
  doAssert frames > 100 and gaps > 100, $frames & " frames, " & $gaps & " gaps"

proc skippedBeforeRefusedFrame(base: seq[byte]) =
  ## A frame of a kind that is refused is a JPEG frame too, also when its length is cut.
  let sof = sofAt(base)
  for (code, status) in [
    (0xC3, jsLossless),
    (0xC5, jsHierarchical),
    (0xC7, jsHierarchical),
    (0xC9, jsArithmetic),
    (0xCB, jsLossless),
    (0xCD, jsHierarchical),
    (0xCF, jsHierarchical),
  ]:
    let refused = patched(base, sof + 1, byte(code))
    let r = peekJpeg(refused[0 .. 1] & @[0xFF'u8, 0xF7, 0, 2] & refused[2 .. ^1])
    doAssert r.status == status and r.info.format == jfJpeg, "FF F7 before " & $code
  let cut = peekJpeg([0xFF'u8, 0xD8, 0xFF, 0xF7, 0, 2, 0xFF, 0xC0, 0])
  doAssert cut.status == jsTruncated and cut.info.format == jfJpeg,
    "FF F7 before a cut frame"

proc jpegFormat(base: seq[byte]) =
  doAssert peekJpeg(base).info.format == jfJpeg, "JPEG peek format"
  let
    lossless = patched(base, sofAt(base) + 1, 0xC3)
    r = peekJpeg(lossless)
  doAssert r.status == jsLossless and r.info.format == jfJpeg, "lossless JPEG format"
  doAssert describe(r) == describe(jsLossless), "lossless JPEG message"
  var dst: array[1, byte]
  let refused = decodeJpeg(base, dst)
  doAssert refused.status == jsBufferSize and refused.info.format == jfJpeg,
    "JPEG format with short output"
  var rows: JpegRows
  doAssert startRows(rows, base).info.format == jfJpeg, "JPEG format at startRows"
  let rowRefusal = nextRows(rows, base, dst)
  doAssert rowRefusal.status == jsBufferSize and rowRefusal.info.format == jfJpeg,
    "JPEG format at nextRows with short output"
  var row = newSeq[byte](peekJpeg(base).info.width * 3)
  let decoded = nextRows(rows, base, row)
  doAssert decoded.written == row.len and decoded.info.format == jfJpeg,
    "JPEG row format"
  let sos = sosAt(base)
  doAssert readIccProfile(base.toOpenArray(0, sos + 1 + be16(base, sos + 2)), row) ==
    jsAbsent, "a complete scan header closes the ICC search"
  doAssert readIccProfile(base.toOpenArray(0, sos - 1), row) == jsTruncated,
    "ICC reports a cut header before a scan"

proc main*() =
  ## Checks JPEG header and decode refusals, including their reported status.
  # ---------------------------------------------------------------- refusals

  testPeekMarkers()
  testPeekCutFrame()

  testFirstScanInfo()

  block refusals:
    let base = fixture("ycc420_64x48_q75")
    let sof = sofAt(base)
    doAssert sof > 0
    frameRefusals(base)
    scanRefusals(base)
    outputRefusals(base)
    tableRefusals(base)
    formatRefusals()
    skippedBeforeRefusedFrame(base)
    jpegFormat(base)

  skippedSof55()

  caps()

  echo "tjpegreadrefusals: ok"

when isMainModule:
  main()
