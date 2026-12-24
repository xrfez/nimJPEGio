## Sequential scans fill missing Huffman slots 0 and 1 with Annex K.
## The original missing-table check refused standard frames with any DHT removed,
## including when only DQT was shared, the decoder was reused or DHT came later.
## Forcing standard tables broke the optimised image. Removing the slot check
## caused an IndexDefect, and accepting an unresolved slot returned jsDamaged.
## Skipping DQT or malformed DHT validation broke the corresponding refusal.
## Applying the defaults to progressive scans broke the progressive refusal.

import nimJPEGio
import utils/jpegread

const
  Width = 35
  Height = 19
  Grey = JpegEncodeOptions(layout: jlGrey, colour: jcGrey, huffman: jhStandard)

proc encoded(opts: JpegEncodeOptions, channels: int): seq[byte] =
  var pixels = newSeq[byte](Width * Height * channels)
  for i in 0 ..< pixels.len:
    pixels[i] = byte((i * 37 + i div 11) and 255)
  doAssert encodeJpeg(pixels, Width, Height, result, opts) == jsOk

proc filterDht(data: openArray[byte], omit: int): seq[byte] =
  ## Drops one DHT segment (the encoder writes one definition per marker).
  result = @[0xFF'u8, 0xD8]
  var last = 2
  var removed = 0
  for (marker, first, stop) in segments(data):
    if marker == 0xC4 and int(data[first + 4]) == omit:
      inc removed
    else:
      result.add data[first ..< stop]
    last = stop
  doAssert removed == 1
  result.add data[last .. ^1]

proc withoutProgressiveDht(data: seq[byte]): seq[byte] =
  let soi = data[0 .. 1]
  result = soi
  var first = 2
  for scan in scanSpans(data):
    let part = dropSegment(soi & data[first ..< scan.stop], 0xC4)
    result.add part[2 .. ^1]
    first = scan.stop
  result.add data[first .. ^1]

proc checkSame(actual, expected: (JpegResult, seq[byte]), label: string) =
  doAssert actual == expected,
    label & " got " & $actual[0].status & " or different pixels"

block missingDht:
  for (layout, colour, sampling, channels) in [
    (jlGrey, jcGrey, jss444, 1),
    (jlRgb, jcYCbCr, jss420, 3),
    (jlRgb, jcYCbCr, jss444, 3),
    (jlCmyk, jcCmyk, jss444, 4),
  ]:
    let
      opts = JpegEncodeOptions(
        layout: layout, colour: colour, subsampling: sampling, huffman: jhStandard
      )
      data = encoded(opts, channels)
      full = decodeFull(data, Stored)
      bare = dropSegment(data, 0xC4)
      (tableStream, image) = splitTables(bare)
      label = $colour & " " & $sampling
    doAssert full[0].ok and full[0].written == Width * Height * channels
    checkSame(decodeFull(bare, Stored), full, label & " without DHT")
    var tables: JpegTables
    doAssert readJpegTables(tableStream, tables) == jsOk
    checkSame(
      decode(image, Stored, full[1].len, tables, true), full, label & " shared DQT"
    )
    let selectors =
      if colour == jcYCbCr:
        @[0, 0x10, 1, 0x11]
      else:
        @[0, 0x10]
    for selector in selectors:
      let partial = filterDht(data, selector)
      checkSame(decodeFull(partial, Stored), full, label & " missing DHT " & $selector)
    if layout == jlGrey:
      let extended = patched(bare, sofAt(bare) + 1, 0xC1)
      checkSame(decodeFull(extended, Stored), full, "extended sequential without DHT")

block otherSlots:
  let
    data = encoded(Grey, 1)
    full = decodeFull(data, Stored)
    bare = dropSegment(data, 0xC4)
  for slot in [2, 3]:
    for selector in [slot shl 4, slot]:
      let absent = patched(bare, sosAt(bare) + 6, byte(selector))
      let r = decodeFull(absent, Stored)[0]
      doAssert r.status == jsMissingTable and r.written == 0,
        "absent selector " & $selector & " got " & $r.status
    var defined = patched(data, sosAt(data) + 6, byte(slot * 0x11))
    for (marker, first, _) in segments(defined):
      if marker == 0xC4:
        defined[first + 4] = defined[first + 4] or byte(slot)
    checkSame(decodeFull(defined, Stored), full, "explicit slot " & $slot)
    let (tableStream, image) = splitTables(defined)
    var tables: JpegTables
    doAssert readJpegTables(tableStream, tables) == jsOk
    checkSame(
      decode(image, Stored, full[1].len, tables, true), full, "shared slot " & $slot
    )

block refusals:
  let
    data = encoded(Grey, 1)
    noQuant = dropSegment(data, 0xDB)
    bare = dropSegment(data, 0xC4)
    malformedDc = headerSegment(data, 0xC4)
    badDc = patched(patched(malformedDc, 5, 2), 7, malformedDc[7] - 2)
    at = sosAt(bare)
    bad = bare[0 ..< at] & badDc & bare[at .. ^1]
  doAssert decodeFull(noQuant, Stored)[0].status == jsMissingTable, "missing DQT"
  doAssert decodeFull(bad, Stored)[0].status == jsBadTable, "malformed DHT"
  var opts = Grey
  opts.progressive = true
  let progressive = encoded(opts, 1)
  doAssert decodeFull(progressive, Stored)[0].ok
  let noDht = withoutProgressiveDht(progressive)
  doAssert decodeFull(noDht, Stored)[0].status == jsMissingTable,
    "progressive without DHT"

block reuse:
  let
    standard = encoded(Grey, 1)
    bare = dropSegment(standard, 0xC4)
  var opts = Grey
  opts.huffman = jhOptimised
  let
    own = encoded(opts, 1)
    (tableStream, shared) = splitTables(own)
    full = decodeFull(own, Stored)
  doAssert full[0].ok and headerSegment(own, 0xC4) != headerSegment(standard, 0xC4)
  var
    dec: JpegDecoder
    tables: JpegTables
    pixels = newSeq[byte](full[1].len)
  doAssert readJpegTables(tableStream, tables) == jsOk
  for data in [bare, own, bare]:
    let r = decodeJpeg(dec, data, pixels, Stored)
    checkSame((r, pixels), full, "reused decoder with stream tables")
  for data in [shared, bare, shared]:
    let r =
      if data == bare:
        decodeJpeg(dec, data, pixels, Stored)
      else:
        decodeJpeg(dec, data, tables, pixels, Stored)
    checkSame((r, pixels), full, "reused decoder with caller tables")
  var standardTables: JpegTables
  doAssert readJpegTables(splitTables(standard)[0], standardTables) == jsOk
  let r = decodeJpeg(dec, own, standardTables, pixels, Stored)
  checkSame((r, pixels), full, "image tables override caller tables")

proc huffmanSegments(data: openArray[byte]): seq[byte] =
  for (marker, first, stop) in segments(data):
    if marker == 0xC4:
      result.add data[first ..< stop]

proc componentScan(data: openArray[byte], id: byte): seq[byte] =
  result = @data[sosAt(data) ..< data.len - 2]
  result[5] = id

block redefinedBetweenScans:
  let standard = encoded(Grey, 1)
  var opts = Grey
  opts.huffman = jhOptimised
  let
    own = encoded(opts, 1)
    rgb =
      encoded(JpegEncodeOptions(layout: jlRgb, colour: jcRgb, huffman: jhStandard), 3)
    bare = dropSegment(rgb, 0xC4)
    prefix = bare[0 ..< sosAt(bare)]
    ids = sofAt(bare) + 10
    scans =
      componentScan(standard, bare[ids]) & huffmanSegments(own) &
      componentScan(own, bare[ids + 3]) & componentScan(own, bare[ids + 6]) &
      @[0xFF'u8, 0xD9]
    full = decodeFull(prefix & huffmanSegments(standard) & scans, Stored)
  doAssert full[0].ok
  checkSame(decodeFull(prefix & scans, Stored), full, "DHT between sequential scans")
