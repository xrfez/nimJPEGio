## Progressive JPEG agrees with the libjpeg fingerprints and baseline pixels.
## Seen to fail with baseline dispatch or reservation, APP/DQT in abbreviated
## streams, DHT before DC refinement, a wrong DHT class, and DRI repeated or
## written at interval zero. Reusing stale Huffman specs changed the second
## baseline, and changing a destination prefix corrupted earlier bytes.
## Omitting metadata, honouring jhStandard in a progressive image, and changing
## the quantisation in the 1x1 baseline comparison also failed.

import std/[assertions, strutils]
import nimJPEGio
import nimJPEGio/encoder {.all.}
import nimJPEGio/bitwriter
import utils/encreference

const
  Prefix = [0x12'u8, 0x34, 0x56]
  Channels = [1, 3, 4, 4]
  Models = [(jlGrey, jcGrey), (jlRgb, jcYCbCr), (jlRgb, jcRgb), (jlCmyk, jcCmyk)]

proc encoded(pixels: openArray[byte], w, h: int, opts: JpegEncodeOptions): seq[byte] =
  result = @[]
  doAssert encodeJpeg(pixels, w, h, result, opts) == jsOk, "valid input refused"

proc decoded(
    data: openArray[byte], size: int, progressive: bool, tables = JpegTables()
): seq[byte] =
  result = newSeq[byte](size)
  let picture = decodeJpeg(data, tables, result, JpegOptions(output: joStored))
  doAssert picture.status == jsOk and picture.written == size and
    picture.mcus == picture.mcusTotal, "incomplete decode " & $picture.status
  doAssert picture.info.progressive == progressive, "wrong frame kind"

block reuse:
  const (W, H) = (17, 200)
  let pixels = referencePixels(W, H, 3, Noise)
  let opts = JpegEncodeOptions(huffman: jhStandard, restartInterval: 5)
  var progressive = opts
  progressive.progressive = true
  let plain = encoded(pixels, W, H, opts)
  let layered = encoded(pixels, W, H, progressive)
  var
    enc: JpegEncoder
    dst = @Prefix
    past = Prefix.len
  for (mode, expected) in [(opts, plain), (progressive, layered), (opts, plain)]:
    doAssert enc.encodeJpeg(pixels, W, H, dst, mode) == jsOk, "reused encoder refused"
    doAssert dst[past .. ^1] == expected, "reused encoder changed the appended image"
    past = dst.len
  doAssert dst == @Prefix & plain & layered & plain, "append changed earlier bytes"

block sharedTables:
  const (W, H) = (33, 31)
  for (layout, colour) in Models:
    let pixels = referencePixels(W, H, Channels[ord(layout)], Noise)
    for huffman in JpegHuffman:
      var opts = JpegEncodeOptions(
        layout: layout,
        colour: colour,
        huffman: huffman,
        sharedTables: true,
        restartInterval: 1,
      )
      var baselineTables = @Prefix
      doAssert writeJpegTables(opts, baselineTables) == jsOk, "baseline tables refused"
      let plain = encoded(pixels, W, H, opts)
      opts.progressive = true
      var stream = @Prefix
      doAssert writeJpegTables(opts, stream) == jsOk, "progressive tables refused"
      doAssert stream == baselineTables, "progressive changed the tables stream"
      var tables: JpegTables
      doAssert readJpegTables(stream.toOpenArray(Prefix.len, stream.high), tables) ==
        jsOk, "shared tables failed to read"
      let data = encoded(pixels, W, H, opts)
      var markers: seq[int]
      for marker in jpegSegments(data):
        markers.add marker.marker
      let expected =
        if colour == jcYCbCr:
          @[0xc2, 0xc4, 0xc4, 0xdd, 0xda]
        else:
          @[0xc2, 0xc4, 0xdd, 0xda]
      doAssert markers == expected, "wrong abbreviated headers for " & $colour
      doAssert decoded(data, pixels.len, true, tables) ==
        decoded(plain, pixels.len, false, tables), "shared pixels differ for " & $colour

block metadata:
  const Comment = [0x6f'u8, 0x6b, 0xff]
  var opts = JpegEncodeOptions(
    progressive: true, density: JpegDensity(x: 72.25, y: 96.75, unit: juInch)
  )
  doAssert addComment(opts.segments, Comment) == jsOk
  let data = encoded([0'u8, 100, 200], 1, 1, opts)
  let header = peekJpeg(data)
  doAssert header.status == jsOk and header.info.progressive,
    "progressive metadata header"
  doAssert header.info.density == JpegDensity(x: 72, y: 97, unit: juInch),
    "progressive density did not round trip"
  var markers: seq[int]
  for marker in jpegSegments(data):
    markers.add marker.marker
    if marker.kind == jkComment:
      doAssert data[marker.body] == @Comment, "progressive comment did not round trip"
  doAssert markers == @[0xe0, 0xfe, 0xdb, 0xdb, 0xc2, 0xc4, 0xc4, 0xda],
    "progressive metadata marker order"
  let original = opts.segments
  doAssert encodeJpeg([0'u8, 100, 200], 1, 1, opts.segments, opts) == jsOk,
    "progressive metadata destination refused"
  doAssert opts.segments == original & data,
    "progressive metadata destination changed bytes"

block outputSize:
  const
    Side = 128
    Reserve = (Side div 8) * (Side div 8) * 6 * (BlockReserve + 4) + 6144
  var
    p: EncodePlan
    opts = JpegEncodeOptions(layout: jlGrey, progressive: true)
  doAssert addComment(opts.segments, Prefix) == jsOk
  let prefix = high(int) - Reserve - opts.segments.len
  doAssert planEncoding(opts, Side, Side, Side * Side, prefix, p) == jsOk,
    "progressive reserve fits remaining output capacity"
  doAssert planEncoding(opts, Side, Side, Side * Side, prefix + 1, p) == jsTooLarge,
    "progressive reserve exceeds remaining output capacity"

block libjpegReference:
  const reference = staticRead("data/enc/progressive.txt")
  let cases = reference.strip.splitLines
  doAssert cases.len == 240, "expected 240 libjpeg progressive references"
  for line in cases:
    let
      fields = line.splitWhitespace
      w = parseInt(fields[0])
      h = parseInt(fields[1])
      (layout, colour) = referenceModel(fields[2])
      pixels = referencePixels(
        w, h, Channels[ord(layout)], parseEnum[ReferencePattern](fields[3])
      )
    doAssert fields[6] == "progressive", "expected a progressive reference: " & line
    var opts = JpegEncodeOptions(
      layout: layout,
      colour: colour,
      quality: parseInt(fields[4]),
      subsampling: parseEnum[JpegSubsampling]("jss" & fields[5]),
      restartInterval: parseInt(fields[7]),
      progressive: true,
    )
    let data = encoded(pixels, w, h, opts)
    let digest = fnv1a(data).toHex.toLowerAscii
    doAssert data.len == parseInt(fields[8]) and digest == fields[9],
      "differs from libjpeg: " & line & " (got " & $data.len & " " & digest & ")"
    opts.huffman = jhStandard
    doAssert encoded(pixels, w, h, opts) == data,
      "progressive used standard tables: " & line
    opts.progressive = false
    let plain = encoded(pixels, w, h, opts)
    doAssert decoded(data, pixels.len, true) == decoded(plain, pixels.len, false),
      "progressive pixels differ: " & line
