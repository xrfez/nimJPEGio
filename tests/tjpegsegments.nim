## Changed the quality split and rounding, removed each clamp bound, and
## rounded the scale before applying it, and changed the defaults and size-status text.
## Changed each marker, disabled or forced chroma and Huffman table emission,
## bypassed colour refusal, swapped AC tables, and changed sampling and identifiers.
## Removing either `requiresInit` pragma let that type's plain declaration compile.
## Changing the density default changed the options held by a constructed object.
## Changed SOF2 to SOF0, changed unused selectors in each progressive SOS,
## enabled progressive by default, and suppressed Annex K in the tables stream
## when progressive was set.

import std/assertions
import nimJPEGio except writeJpegTables
import nimJPEGio/[huffcode, quant, scanwriter, segments, tables, types]

static:
  doAssert not compiles(
    block:
      var opts: JpegEncodeOptions
      discard opts
  ), "JpegEncodeOptions requires an initializer"
  doAssert not compiles(
    block:
      var component: FrameComponent
      discard component
  ), "FrameComponent requires an initializer"

type QualitySteps = object
  quality: int
  luma, chroma: array[64, byte]

# Baseline quantisation steps in wire order, calculated from T.81 K.1 and K.2.
const Steps = [
  QualitySteps(
    quality: 1,
    luma: [
      255'u8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    ],
    chroma: [
      255'u8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
      255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    ],
  ),
  QualitySteps(
    quality: 25,
    luma: [
      32'u8, 22, 24, 28, 24, 20, 32, 28, 26, 28, 36, 34, 32, 38, 48, 80, 52, 48, 44, 44,
      48, 98, 70, 74, 58, 80, 116, 102, 122, 120, 114, 102, 112, 110, 128, 144, 184,
      156, 128, 136, 174, 138, 110, 112, 160, 218, 162, 174, 190, 196, 206, 208, 206,
      124, 154, 226, 242, 224, 200, 240, 184, 202, 206, 198,
    ],
    chroma: [
      34'u8, 36, 36, 48, 42, 48, 94, 52, 52, 94, 198, 132, 112, 132, 198, 198, 198, 198,
      198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198,
      198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198,
      198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198, 198,
    ],
  ),
  QualitySteps(
    quality: 50,
    luma: [
      16'u8, 11, 12, 14, 12, 10, 16, 14, 13, 14, 18, 17, 16, 19, 24, 40, 26, 24, 22, 22,
      24, 49, 35, 37, 29, 40, 58, 51, 61, 60, 57, 51, 56, 55, 64, 72, 92, 78, 64, 68,
      87, 69, 55, 56, 80, 109, 81, 87, 95, 98, 103, 104, 103, 62, 77, 113, 121, 112,
      100, 120, 92, 101, 103, 99,
    ],
    chroma: [
      17'u8, 18, 18, 24, 21, 24, 47, 26, 26, 47, 99, 66, 56, 66, 99, 99, 99, 99, 99, 99,
      99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
      99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
      99, 99, 99, 99,
    ],
  ),
  QualitySteps(
    quality: 75,
    luma: [
      8'u8, 6, 6, 7, 6, 5, 8, 7, 7, 7, 9, 9, 8, 10, 12, 20, 13, 12, 11, 11, 12, 25, 18,
      19, 15, 20, 29, 26, 31, 30, 29, 26, 28, 28, 32, 36, 46, 39, 32, 34, 44, 35, 28,
      28, 40, 55, 41, 44, 48, 49, 52, 52, 52, 31, 39, 57, 61, 56, 50, 60, 46, 51, 52, 50,
    ],
    chroma: [
      9'u8, 9, 9, 12, 11, 12, 24, 13, 13, 24, 50, 33, 28, 33, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50,
    ],
  ),
  QualitySteps(
    quality: 90,
    luma: [
      3'u8, 2, 2, 3, 2, 2, 3, 3, 3, 3, 4, 3, 3, 4, 5, 8, 5, 5, 4, 4, 5, 10, 7, 7, 6, 8,
      12, 10, 12, 12, 11, 10, 11, 11, 13, 14, 18, 16, 13, 14, 17, 14, 11, 11, 16, 22,
      16, 17, 19, 20, 21, 21, 21, 12, 15, 23, 24, 22, 20, 24, 18, 20, 21, 20,
    ],
    chroma: [
      3'u8, 4, 4, 5, 4, 5, 9, 5, 5, 9, 20, 13, 11, 13, 20, 20, 20, 20, 20, 20, 20, 20,
      20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20,
      20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20,
      20, 20,
    ],
  ),
  QualitySteps(
    quality: 100,
    luma: [
      1'u8, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    ],
    chroma: [
      1'u8, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
      1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    ],
  ),
]

block optionDefaults:
  type Holder = object
    opts: JpegEncodeOptions = JpegEncodeOptions()

  let opts = Holder().opts
  doAssert opts.layout == jlRgb and opts.stride == 0 and opts.quality == 75 and
    opts.colour == jcDefault and opts.subsampling == jss420 and
    opts.huffman == jhOptimised and not opts.progressive and opts.restartInterval == 0 and
    not opts.sharedTables and opts.inverted == jiAuto and
    opts.density == JpegDensity(x: 1, y: 1) and opts.segments.len == 0,
    "writer option defaults"
  doAssert ord(jsBadSize) == ord(jsBadColour) + 1 and
    describe(jsBadSize) == "invalid dimensions, stride, channels or orientation",
    "size status"

block componentDefaults:
  let
    component = FrameComponent(id: 1)
    frame = FrameComponents(count: 1)
  doAssert component.id == 1 and component.hSamp == 1 and component.vSamp == 1 and
    component.table == 0, "short component constructor"
  for entry in frame.entries:
    doAssert entry.id == 0 and entry.hSamp == 1 and entry.vSamp == 1 and entry.table == 0,
      "default frame entry"

proc wireOrder(table: array[64, byte]): array[64, byte] =
  for k, i in Zigzag:
    result[k] = table[i]

block scaledTables:
  for expected in Steps:
    doAssert wireOrder(scaleQuantTable(AnnexKLumaQuant, expected.quality)) ==
      expected.luma, "luma steps at quality " & $expected.quality
    doAssert wireOrder(scaleQuantTable(AnnexKChromaQuant, expected.quality)) ==
      expected.chroma, "chroma steps at quality " & $expected.quality

  # At 33, libjpeg truncates 5000/33 to 151 before rounding each step.
  doAssert scaleQuantTable(AnnexKChromaQuant, 33)[4] == 149, "quality scale truncation"

block qualityLimits:
  for q in [0, -5, low(int), 101, high(int)]:
    let expected =
      if q < 1:
        Steps[0]
      else:
        Steps[^1]
    doAssert wireOrder(scaleQuantTable(AnnexKLumaQuant, q)) == expected.luma and
      wireOrder(scaleQuantTable(AnnexKChromaQuant, q)) == expected.chroma,
      "clamped quality " & $q

proc checkSegment(dst: var seq[byte], expected: openArray[byte], name: string) =
  doAssert dst == @[0x12'u8, 0x34] & @expected, name & " bytes or prefix"
  dst.setLen 2

block markerBytes:
  var dst = @[0x12'u8, 0x34]
  let frame = frameComponents(jcYCbCr, jss422)
  dst.writeSoi()
  dst.checkSegment([0xff'u8, 0xd8], "SOI")
  dst.writeApp0()
  dst.checkSegment(
    [0xff'u8, 0xe0, 0, 16, 74, 70, 73, 70, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0], "APP0"
  )
  dst.writeApp14(false)
  dst.checkSegment(
    [0xff'u8, 0xee, 0, 14, 65, 100, 111, 98, 101, 0, 100, 0, 0, 0, 0, 0], "APP14"
  )
  dst.writeApp14(true)
  dst.checkSegment(
    [0xff'u8, 0xee, 0, 14, 65, 100, 111, 98, 101, 0, 100, 0, 0, 0, 0, 2], "APP14 YCCK"
  )
  for expected in Steps:
    dst.writeDqt(0, scaleQuantTable(AnnexKLumaQuant, expected.quality))
    dst.checkSegment(
      @[0xff'u8, 0xdb, 0, 67, 0] & @(expected.luma), "DQT luma " & $expected.quality
    )
    dst.writeDqt(1, scaleQuantTable(AnnexKChromaQuant, expected.quality))
    dst.checkSegment(
      @[0xff'u8, 0xdb, 0, 67, 1] & @(expected.chroma), "DQT chroma " & $expected.quality
    )
  dst.writeSof0(0x0102, 0x0304, frame)
  dst.checkSegment(
    [0xff'u8, 0xc0, 0, 17, 8, 3, 4, 1, 2, 3, 1, 0x21, 0, 2, 0x11, 1, 3, 0x11, 1], "SOF0"
  )
  dst.writeSof2(0x0102, 0x0304, frame)
  dst.checkSegment(
    [0xff'u8, 0xc2, 0, 17, 8, 3, 4, 1, 2, 3, 1, 0x21, 0, 2, 0x11, 1, 3, 0x11, 1], "SOF2"
  )
  dst.writeDht(hcDc, 0, AnnexKLumaDc)
  dst.checkSegment(
    [
      0xff'u8, 0xc4, 0, 31, 0, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2,
      3, 4, 5, 6, 7, 8, 9, 10, 11,
    ],
    "DHT",
  )
  dst.writeDri(0x0123)
  dst.checkSegment([0xff'u8, 0xdd, 0, 4, 1, 0x23], "DRI")
  dst.writeSos(frame)
  dst.checkSegment([0xff'u8, 0xda, 0, 12, 3, 1, 0, 2, 0x11, 3, 0x11, 0, 63, 0], "SOS")
  dst.writeProgressiveSos(frame.entries.toOpenArray(0, 2), 0, 0, 0, 1)
  dst.checkSegment(
    [0xff'u8, 0xda, 0, 12, 3, 1, 0, 2, 0x10, 3, 0x10, 0, 0, 1], "DC first SOS"
  )
  dst.writeProgressiveSos(frame.entries.toOpenArray(0, 2), 0, 0, 1, 0)
  dst.checkSegment(
    [0xff'u8, 0xda, 0, 12, 3, 1, 0, 2, 0, 3, 0, 0, 0, 0x10], "DC refinement SOS"
  )
  dst.writeProgressiveSos(frame.entries.toOpenArray(2, 2), 1, 63, 0, 1)
  dst.checkSegment([0xff'u8, 0xda, 0, 8, 1, 3, 1, 1, 63, 1], "AC first SOS")
  dst.writeEoi()
  dst.checkSegment([0xff'u8, 0xd9], "EOI")

const Models = [
  (jlGrey, jcGrey, [1, 0, 0, 0]),
  (jlRgb, jcYCbCr, [1, 2, 3, 0]),
  (jlRgba, jcRgb, [82, 71, 66, 0]),
  (jlCmyk, jcCmyk, [67, 77, 89, 75]),
  (jlCmyk, jcYcck, [1, 2, 3, 4]),
]

block storedModels:
  for (layout, expected) in [
    (jlGrey, jcGrey),
    (jlRgb, jcYCbCr),
    (jlRgba, jcYCbCr),
    (jlCmyk, jcCmyk),
    (jlBgr, jcYCbCr),
    (jlBgra, jcYCbCr),
  ]:
    doAssert storedColour(JpegEncodeOptions(layout: layout)) == expected,
      "default colour for " & $layout
  for layout in JpegLayout:
    for colour in jcGrey .. jcYcck:
      let allowed =
        case layout
        of jlGrey:
          colour == jcGrey
        of jlRgb, jlRgba, jlBgr, jlBgra:
          colour in {jcRgb, jcYCbCr}
        of jlCmyk:
          colour in {jcCmyk, jcYcck}
      if not allowed:
        var dst = @[1'u8, 2, 3]
        let status =
          writeJpegTables(JpegEncodeOptions(layout: layout, colour: colour), dst)
        doAssert status == jsBadColour and dst == @[1'u8, 2, 3],
          "incompatible model must leave dst unchanged"

proc abbreviatedPicture(frame: FrameComponents, mode: JpegHuffman): seq[byte] =
  var
    scans: array[4, ScanComponent]
    codes: ScanCodes
  for i in 0 ..< frame.count:
    let c = frame.entries[i]
    scans[i] = ScanComponent(
      hSamp: int(c.hSamp),
      vSamp: int(c.vSamp),
      table: int(c.table),
      blocks: newSeq[QuantizedBlock](int(c.hSamp) * int(c.vSamp)),
    )
  let
    dc =
      if mode == jhStandard:
        AnnexKLumaDc
      else:
        HuffSpec(counts: [1'u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    ac = if mode == jhStandard: AnnexKLumaAc else: dc
  doAssert buildCodes(dc, codes[hcDc][0]) and buildCodes(ac, codes[hcAc][0])
  result.writeSoi()
  result.writeSof0(8, 8, frame)
  if mode == jhOptimised:
    result.writeDht(hcDc, 0, dc)
    result.writeDht(hcAc, 0, ac)
  if frame.entries[1].table == 1:
    let
      dc1 = if mode == jhStandard: AnnexKChromaDc else: dc
      ac1 = if mode == jhStandard: AnnexKChromaAc else: ac
    doAssert buildCodes(dc1, codes[hcDc][1]) and buildCodes(ac1, codes[hcAc][1])
    if mode == jhOptimised:
      result.writeDht(hcDc, 1, dc1)
      result.writeDht(hcAc, 1, ac1)
  result.writeSos(frame)
  doAssert writeScan(result, scans.toOpenArray(0, frame.count - 1), 8, 8, 0, codes)
  result.writeEoi()

block tablesStreams:
  for (layout, colour, _) in Models:
    let
      chroma = colour in {jcYCbCr, jcYcck}
      frame = frameComponents(colour, jss420)
    for mode in JpegHuffman:
      let opts =
        JpegEncodeOptions(layout: layout, colour: colour, quality: 50, huffman: mode)
      var dst = @[0x21'u8, 0x43]
      doAssert writeJpegTables(opts, dst) == jsOk,
        "tables write for " & $colour & " " & $mode
      doAssert dst[0 .. 1] == @[0x21'u8, 0x43], "tables append prefix"
      var
        progressive = opts
        progressiveTables = @[0x21'u8, 0x43]
      progressive.progressive = true
      doAssert writeJpegTables(progressive, progressiveTables) == jsOk and
        progressiveTables == dst, "progressive changed standalone tables for " & $colour
      let data = dst[2 ..^ 1]
      let expectedLen =
        if mode == jhStandard:
          if chroma: 574 else: 289
        else:
          if chroma: 142 else: 73
      doAssert data.len == expectedLen,
        "tables stream length for " & $colour & " " & $mode
      doAssert data[0 .. 6] == @[0xff'u8, 0xd8, 0xff, 0xdb, 0, 67, 0] and
        data[7 .. 70] == @(Steps[2].luma) and data[^2 ..^ 1] == @[0xff'u8, 0xd9],
        "tables stream luma and bounds"
      if chroma:
        doAssert data[71 .. 75] == @[0xff'u8, 0xdb, 0, 67, 1] and
          data[76 .. 139] == @(Steps[2].chroma), "tables stream chroma"
      if mode == jhStandard:
        let dc = if chroma: 140 else: 71
        doAssert data[dc .. dc + 8] == @[0xff'u8, 0xc4, 0, 31, 0, 0, 1, 5, 1] and
          data[dc + 21 .. dc + 24] == @[0'u8, 1, 2, 3] and data[dc + 32] == 11,
          "tables stream T.81 K.3 DC counts and symbols"
      var tables: JpegTables
      doAssert readJpegTables(data, tables) == jsOk,
        "read tables for " & $colour & " " & $mode
      let picture = abbreviatedPicture(frame, mode)
      var pixels = newSeq[byte](8 * 8 * frame.count)
      let decoded = decodeJpeg(
        picture, tables, pixels, JpegOptions(output: joStored, colour: colour)
      )
      doAssert decoded.status == jsOk and decoded.written == pixels.len,
        "decode abbreviated " & $colour & " " & $mode
      for pixel in pixels:
        doAssert pixel == 128, "flat abbreviated sample for " & $colour & " " & $mode

block headerFacts:
  for (_, colour, ids) in Models:
    for sampling in JpegSubsampling:
      let
        frame = frameComponents(colour, sampling)
        jfif = colour in {jcGrey, jcYCbCr}
        ycck = colour == jcYcck
        chroma = colour in {jcYCbCr, jcYcck}
        h = if chroma and sampling != jss444: 2 else: 1
        v = if chroma and sampling == jss420: 2 else: 1
        expectedH = [
          h,
          int(frame.count > 1),
          int(frame.count > 1),
          if ycck:
            h
          else:
            int(frame.count == 4),
        ]
        expectedV = [
          v,
          int(frame.count > 1),
          int(frame.count > 1),
          if ycck:
            v
          else:
            int(frame.count == 4),
        ]
      var data: seq[byte]
      data.writeSoi()
      if jfif:
        data.writeApp0()
      else:
        data.writeApp14(ycck)
      data.writeSof0(17, 9, frame)
      data.writeDri(300)
      data.writeSos(frame)
      let header = peekJpeg(data)
      doAssert header.status == jsOk, "peek header for " & $colour & " " & $sampling
      let info = header.info
      doAssert info.width == 17 and info.height == 9 and info.colour == colour and
        info.ids == ids and info.jfif == jfif and info.adobe == (not jfif) and
        info.adobeTransform == (if ycck: 2 else: 0) and info.hSamp == expectedH and
        info.vSamp == expectedV and info.restartInterval == 300,
        "header facts for " & $colour & " " & $sampling

block clampedDqt:
  for q in [-1, -5, 101]:
    var data: seq[byte]
    doAssert writeJpegTables(JpegEncodeOptions(quality: q), data) == jsOk
    let expected =
      if q < 1:
        Steps[0]
      else:
        Steps[^1]
    doAssert data[7 .. 70] == @(expected.luma) and data[76 .. 139] == @(expected.chroma),
      "clamped DQT at quality " & $q
