## Returning jsBadTable for every caller table refused valid tiles. Omitting
## the baseline or progressive Huffman fallback failed at the first missing
## code. Dropping the missing-table checks accepted incomplete sets. Removing
## validation accepted wrong-precision or inconsistent tables, or failed when
## building a quantiser from a zero step. Ignoring 16-bit steps changed pixels.
## Leaving wideQuant set after an 8-bit DQT read over a 16-bit one refused the
## valid baseline tile at the redefinition (`tile encode failed: jsBadTable`).

import std/[assertions, importutils]
import nimJPEGio
import nimJPEGio/segmentwalk
import utils/encreference

privateAccess(JpegTables)

const
  Prefix = [9'u8, 8, 7]
  Width = 33
  Height = 21
  Models = [
    (jlGrey, jcGrey),
    (jlRgb, jcYCbCr),
    (jlRgb, jcRgb),
    (jlCmyk, jcCmyk),
    (jlCmyk, jcYcck),
  ]
  Channels = [1, 3, 4, 4]

proc tablesIn(bytes: openArray[byte]): JpegTables =
  doAssert readJpegTables(bytes, result) == jsOk, "could not read fixture tables"

proc tableBytes(opts: JpegEncodeOptions): seq[byte] =
  result = @[]
  doAssert writeJpegTables(opts, result) == jsOk, "could not write reference tables"

proc reference(pixels: openArray[byte], w, h: int, opts: JpegEncodeOptions): seq[byte] =
  result = @[]
  doAssert encodeJpeg(pixels, w, h, result, opts) == jsOk, "reference encode failed"

proc decoded(
    bytes: openArray[byte], tables: JpegTables, size: int, opts: JpegEncodeOptions
): seq[byte] =
  let output =
    case opts.layout
    of jlGrey: joGrey
    of jlCmyk: joCmyk
    else: joRgb
  var dec: JpegDecoder
  result = newSeq[byte](size)
  let res = decodeJpeg(
    dec,
    bytes,
    tables,
    result,
    JpegOptions(output: output, colour: opts.colour, inverted: opts.inverted),
  )
  doAssert res.status == jsOk and res.written == size and res.mcus == res.mcusTotal,
    "tile did not decode in full: " & $res.status
  doAssert res.info.progressive == opts.progressive, "tile has the wrong frame kind"

proc appendTile(
    enc: var JpegEncoder,
    dst: var seq[byte],
    pixels: openArray[byte],
    w, h: int,
    tables: JpegTables,
    opts: JpegEncodeOptions,
): seq[byte] =
  let before = dst
  let status = encodeJpeg(enc, pixels, w, h, tables, dst, opts)
  doAssert status == jsOk, "tile encode failed: " & $status
  doAssert dst.len > before.len and dst[0 ..< before.len] == before,
    "tile append changed the prefix"
  result = dst[before.len .. ^1]
  for segment in jpegSegments(result):
    doAssert segment.marker != 0xdb and segment.marker notin 0xe0 .. 0xef,
      "tile emitted a DQT or APP marker"

proc dht(stream: var seq[byte], selector, length: byte, symbols: openArray[byte]) =
  let size = 19 + symbols.len
  stream.add [0xff'u8, 0xc4, byte(size shr 8), byte(size and 255), selector]
  for i in 1'u8 .. 16'u8:
    stream.add(
      if i == length:
        byte(symbols.len)
      else:
        0'u8
    )
  stream.add symbols

proc customBytes(progressive, sparse: bool): seq[byte] =
  result = tableBytes(JpegEncodeOptions(layout: jlGrey, quality: 41))
  result.setLen(result.len - 2)
  result.dht(0, 4, [11'u8, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
  var ac = @[0'u8]
  if not sparse:
    for run in countdown(15, 0):
      for size in 0 .. 10:
        if size != 0 or run == 15 or (progressive and run != 0):
          ac.add byte(run shl 4 or size)
  result.dht(0x10, 8, ac)
  result.add [0xff'u8, 0xd9]

proc wideBytes(steps: array[64, uint16]): seq[byte] =
  result = @[0xff'u8, 0xd8, 0xff, 0xdb, 0, 131, 0x10]
  for step in steps:
    result.add [byte(step shr 8), byte(step and 255)]
  result.add [0xff'u8, 0xd9]

proc huffmanSelectors(data: openArray[byte]): seq[byte] =
  var pos = 2
  result = @[]
  while true:
    var span: SegmentSpan
    doAssert nextSegment(data, pos, span) == jsOk and span.marker != -1,
      "incomplete tile stream"
    if span.marker == 0xd9:
      break
    if span.marker == 0xc4:
      result.add data[span.a]

proc refused(
    tables: JpegTables,
    status: JpegStatus,
    label: string,
    opts = JpegEncodeOptions(layout: jlGrey),
) =
  var enc: JpegEncoder
  var dst = @Prefix
  let pixels = [246'u8, 102, 11, 163]
  let actual = encodeJpeg(
    enc, pixels.toOpenArray(0, Channels[ord(opts.layout)] - 1), 1, 1, tables, dst, opts
  )
  doAssert actual == status, label & ": expected " & $status & ", got " & $actual
  doAssert dst == @Prefix, label & ": refusal changed the prefix"

block matchingOptions:
  var enc: JpegEncoder
  var dst = @Prefix
  for (layout, colour) in Models:
    let pixels = referencePixels(Width, Height, Channels[ord(layout)], Noise)
    for sampling in JpegSubsampling:
      for progressive in [false, true]:
        for huffman in JpegHuffman:
          let opts = JpegEncodeOptions(
            layout: layout,
            colour: colour,
            subsampling: sampling,
            quality: 41,
            progressive: progressive,
            huffman: huffman,
            restartInterval: 2,
            sharedTables: true,
          )
          let tables = tablesIn(tableBytes(opts))
          var tileOpts = opts
          tileOpts.quality = 100
          tileOpts.sharedTables = false
          tileOpts.huffman = if huffman == jhStandard: jhOptimised else: jhStandard
          let tile = appendTile(enc, dst, pixels, Width, Height, tables, tileOpts)
          let label = $colour & " " & $sampling & " " & $progressive & " " & $huffman
          doAssert tile == reference(pixels, Width, Height, opts),
            "matching options changed shared bytes: " & label
          var plain = opts
          plain.sharedTables = false
          plain.inverted = jiNo
          doAssert decoded(tile, tables, pixels.len, opts) ==
            decoded(
              reference(pixels, Width, Height, plain), JpegTables(), pixels.len, plain
            ), "caller-table pixels differ from ordinary encode: " & label

block customHuffman:
  let pixels = referencePixels(Width, Height, 1, Noise)
  var enc: JpegEncoder
  var dst = @Prefix
  for progressive in [false, true]:
    let opts = JpegEncodeOptions(
      layout: jlGrey, quality: 41, progressive: progressive, restartInterval: 2
    )
    let plain = reference(pixels, Width, Height, opts)
    for sparse in [false, true]:
      let tables = tablesIn(customBytes(progressive, sparse))
      let tile = appendTile(enc, dst, pixels, Width, Height, tables, opts)
      let selectors = huffmanSelectors(tile)
      for selector in selectors:
        doAssert selector == 0x10, "replaced the usable DC table"
      doAssert (selectors.len != 0) == sparse, "wrong AC table fallback"
      doAssert decoded(tile, tables, pixels.len, opts) ==
        decoded(plain, JpegTables(), pixels.len, opts), "custom codes changed pixels"

block quantisationPrecision:
  var enc: JpegEncoder
  var dst = @Prefix
  let opts = JpegEncodeOptions(layout: jlGrey, progressive: true)
  var steps = arrayWith(65535'u16, 64)
  steps[0] = 300
  let tables = tablesIn(wideBytes(steps))
  let tile = appendTile(enc, dst, [246'u8], 1, 1, tables, opts)
  doAssert decoded(tile, tables, 1, opts) == @[241'u8], "wide quantisation changed DC"
  steps[0] = 256
  let tied = tablesIn(wideBytes(steps))
  for (sample, expected) in [(144'u8, 160'u8), (112'u8, 96'u8)]:
    let tile = appendTile(enc, dst, [sample], 1, 1, tied, opts)
    doAssert decoded(tile, tied, 1, opts) == @[expected],
      "wide quantisation tie rounded wrong"
  refused(tables, jsBadTable, "wide DQT in baseline")
  refused(
    tablesIn(wideBytes(arrayWith(23'u16, 64))),
    jsBadTable,
    "16-bit DQT with byte-sized steps in baseline",
  )
  let baseline = JpegEncodeOptions(layout: jlGrey)
  var redefined = tables
  doAssert readJpegTables(tableBytes(baseline), redefined) == jsOk
  let narrow = appendTile(enc, dst, [246'u8], 1, 1, redefined, baseline)
  doAssert decoded(narrow, redefined, 1, baseline) ==
    decoded(reference([246'u8], 1, 1, baseline), JpegTables(), 1, baseline),
    "an 8-bit DQT redefinition kept the previous precision"

block refusals:
  let opts = JpegEncodeOptions(layout: jlGrey, huffman: jhStandard)
  let tables = tablesIn(tableBytes(opts))
  var missing = tables
  missing.hasQuant[0] = false
  refused(missing, jsMissingTable, "missing quantisation table")
  refused(
    tables, jsMissingTable, "missing chroma quantisation table", JpegEncodeOptions()
  )
  missing = tables
  missing.ac[0].valid = false
  for progressive in [false, true]:
    refused(
      missing,
      jsMissingTable,
      "missing Huffman table",
      JpegEncodeOptions(layout: jlGrey, progressive: progressive),
    )
  missing.dc[2] = missing.dc[0]
  missing.dc[0].valid = false
  refused(missing, jsMissingTable, "only an unused Huffman table")
  var zero = tableBytes(opts)
  zero[7] = 0
  refused(tablesIn(zero), jsBadTable, "zero quantisation step")
  var oversized = tables
  oversized.quant[0][5] = 256
  refused(oversized, jsBadTable, "8-bit DQT with wide step")
  var malformed = tables
  malformed.dc[0].maxcode[1] = high(int32)
  refused(malformed, jsBadTable, "impossible Huffman count")
  malformed = tables
  malformed.dc[0].fast[0] = 0
  refused(malformed, jsBadTable, "inconsistent Huffman lookup")
  var duplicate = tableBytes(JpegEncodeOptions(layout: jlGrey))
  duplicate.setLen(duplicate.len - 2)
  duplicate.dht(0, 2, [0'u8, 0])
  duplicate.dht(0x10, 1, [0'u8])
  duplicate.add [0xff'u8, 0xd9]
  refused(tablesIn(duplicate), jsBadTable, "duplicate Huffman symbols")
  var metadata = opts
  doAssert addComment(metadata.segments, Prefix) == jsOk
  refused(tables, jsBadMetadata, "metadata in a tile", metadata)

block aliasing:
  let opts = JpegEncodeOptions(layout: jlGrey)
  let tables = tablesIn(tableBytes(opts))
  var enc: JpegEncoder
  var dst = @Prefix & @[246'u8]
  let status =
    encodeJpeg(enc, dst.toOpenArray(Prefix.len, dst.high), 1, 1, tables, dst, opts)
  doAssert status == jsOk and dst[0 .. Prefix.len] == @Prefix & @[246'u8],
    "tile append changed the aliased pixels"
  doAssert decoded(dst.toOpenArray(Prefix.len + 1, dst.high), tables, 1, opts) ==
    decoded(reference([246'u8], 1, 1, opts), JpegTables(), 1, opts),
    "appending the tile changed its input pixels"
