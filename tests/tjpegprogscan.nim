## Checks first and refinement scan entropy and Huffman specifications against progressive JPEGs.
## Logical DC shifts, signed AC shifts, missing ZRLs, and altered EOB run
## limits or flushes change the expected counts or bytes. Removing restart
## handling or using stored padding for DC changes the entropy. Bypassing
## the band, geometry, category, missing-code or rollback checks fails refusals.
## Changing the DC shift at Al 2 or boosting the count of DC category 5
## fails the fixture entropy or optimized table comparisons.
## Treating zero as an inferred frame maximum or accepting an oversized
## coefficient store lets either scan pass accept invalid geometry.
## Skipping correction bits, sending ZRL past the last new coefficient,
## dropping a flush, changing either run limit, or using a stored dummy DC
## bit changes the refinement counts or bytes. Reserving 510 bytes fails
## the checked padding write for the maximum refined block. Altering a refinement
## byte or adding a Huffman symbol to its counts fails the fixture comparisons.
## Shifting either single-position band endpoint loses its value. Adding one
## to runs of 15, 16, 17, 31, 32 or 62 zeros changes the counts. An extra EOB
## after a band ending in a value or a missing EOB for an empty band or trailing
## zeros also changes the counts. Flipping the last correction slot changes the
## full-buffer bytes, and bypassing the buffer entry check accepts invalid
## pending counts.

import std/[assertions, importutils, strutils]
import nimJPEGio
import nimJPEGio/[bitwriter, huffcode, scanwriter]
import nimJPEGio/progwriter {.all.}
import utils/jpegread

privateAccess(EobState)
privateAccess(ProgressiveBand)
privateAccess(JpegDecoder)
privateAccess(HuffCodes)

# These scans use transformed padding blocks from the synthetic fixture encoder.
# Their DC differences or raw bits differ from those of predictor-based dummies.
const PaddedDcFixtures = [
  "enc_prog_default_420_35x19", "enc_prog_nosa_420_35x19", "enc_prog_dcfirst_422_33x20",
  "enc_prog_deep2_420_40x24", "enc_prog_rst_420_48x24", "enc_prog_rst_nosa_420_32x24",
  "enc_prog_odd_40x27", "enc_prog_h4_41x9", "enc_prog_v4_9x41", "enc_prog_420_1x7",
  "enc_prog_420_7x1", "enc_prog_420_2x7", "enc_prog_420_7x2", "enc_prog_420_3x7",
  "enc_prog_420_7x3", "enc_prog_420_4x7", "enc_prog_420_7x4", "enc_prog_420_5x7",
  "enc_prog_420_7x5",
]

const PaddedDcRefinements = [
  ("enc_prog_default_420_35x19", 6),
  ("enc_prog_deep2_420_40x24", 7),
  ("enc_prog_deep2_420_40x24", 14),
  ("enc_prog_rst_420_48x24", 6),
  ("enc_prog_odd_40x27", 6),
  ("enc_prog_h4_41x9", 6),
  ("enc_prog_v4_9x41", 6),
  ("enc_prog_420_7x1", 6),
  ("enc_prog_420_2x7", 6),
  ("enc_prog_420_7x2", 6),
  ("enc_prog_420_3x7", 6),
  ("enc_prog_420_7x3", 6),
  ("enc_prog_420_4x7", 6),
  ("enc_prog_420_7x4", 6),
  ("enc_prog_420_5x7", 6),
  ("enc_prog_420_7x5", 6),
]

type
  ScanTables = object
    specs: array[HuffClass, array[2, HuffSpec]]
    codes: ScanCodes
    restart: uint16

  FixtureStats = object
    first, refined, omitted, tables: int

  Band = tuple[ss, se, al: int]
  SymbolCount = tuple[symbol: byte, count: int64]

proc readScanTables(tables: var ScanTables, data: openArray[byte], first, last: int) =
  var p = first
  while p < last:
    let stop = p + 2 + be16(data, p + 2)
    case data[p + 1]
    of 0xC4:
      var q = p + 4
      while q < stop:
        let
          kind = HuffClass(data[q] shr 4)
          slot = int(data[q] and 15)
        var spec: HuffSpec
        inc q
        var n = 0
        for length in 1 .. 16:
          spec.counts[length] = data[q]
          n += int(data[q])
          inc q
        for j in 0 ..< n:
          spec.values[j] = data[q + j]
        tables.specs[kind][slot] = spec
        doAssert buildCodes(spec, tables.codes[kind][slot]), "fixture DHT"
        q += n
    of 0xDD:
      tables.restart = uint16(be16(data, p + 4))
    else:
      discard
    p = stop

proc scanComponents(
    dec: JpegDecoder, header: openArray[byte], kind: HuffClass
): seq[ScanComponent] =
  for i in 0 ..< int(header[0]):
    let id = int(header[1 + 2 * i])
    for ci in 0 ..< dec.ncomp:
      let c = dec.comps[ci]
      if c.id == id:
        let selector = int(header[2 + 2 * i])
        var component = ScanComponent(
          hSamp: c.h,
          vSamp: c.v,
          table: (if kind == hcDc: selector shr 4 else: selector and 15),
          blocks: newSeq[QuantizedBlock](c.gridW * c.gridH),
        )
        for j in 0 ..< component.blocks.len:
          for k in 0 .. 63:
            component.blocks[j][k] = dec.coefs[ci][j * 64 + k]
        result.add move(component)
  doAssert result.len == int(header[0]), "fixture component selection"

func frame(width, height: int, hMax = 1, vMax = 1): ScanFrame =
  ScanFrame(width: width, height: height, hMax: hMax, vMax: vMax)

proc compareFixture(name: string, data: openArray[byte]): FixtureStats =
  let info = peekJpeg(data).info
  var
    dec: JpegDecoder
    pixels = newSeq[byte](outputSize(info, Stored))
  doAssert decodeJpeg(dec, data, pixels, JpegOptions(output: joStored, maxScans: 900)).ok,
    "fixture decode " & name
  var hMax, vMax = 1
  for i in 0 ..< dec.ncomp:
    hMax = max(hMax, dec.comps[i].h)
    vMax = max(vMax, dec.comps[i].v)
    for al in dec.coefAl[i]:
      doAssert al == 0, "incomplete fixture coefficients " & name
  let geometry = frame(info.width, info.height, hMax, vMax)
  var
    pos = 2
    tables: ScanTables
  for i, sp in scanSpans(data):
    readScanTables(tables, data, pos, sp.start)
    pos = sp.stop
    let
      header = scanBody(data, i)
      (ss, se, al) = (int(header[^3]), int(header[^2]), int(header[^1] and 15))
      ah = int(header[^1] shr 4)
    if (i == 0 and name in PaddedDcFixtures) or (name, i) in PaddedDcRefinements:
      inc result.omitted
    else:
      let
        label = name & " scan " & $i
        kind = if ss == 0: hcDc else: hcAc
        components = scanComponents(dec, header, kind)
      var dst: seq[byte] = @[]
      doAssert writeProgressiveScan(
        dst, components, geometry, tables.restart, ss, se, ah, al, tables.codes
      ), "fixture write refused " & label
      doAssert dst == data[sp.hdrEnd ..< sp.stop], "fixture entropy differs " & label
      if ah == 0:
        inc result.first
      else:
        inc result.refined
      if not name.startsWith("enc_"):
        var counts: ScanCounts
        doAssert countProgressiveScan(
          components, geometry, tables.restart, ss, se, ah, al, counts
        ), "fixture count refused " & label
        for slot in 0 .. 1:
          if counts[kind][slot] != default(array[257, int64]):
            doAssert optimalSpec(counts[kind][slot]) == tables.specs[kind][slot],
              "fixture optimal DHT differs " & label & " table " & $slot
            inc result.tables

func plane(blocks: int): ScanComponent =
  ScanComponent(hSamp: 1, vSamp: 1, blocks: newSeq[QuantizedBlock](blocks))

proc singleTable(kind: HuffClass, symbols: openArray[byte], length = 3): ScanCodes =
  var spec: HuffSpec
  spec.counts[length] = byte(symbols.len)
  for i, symbol in symbols:
    spec.values[i] = symbol
  doAssert buildCodes(spec, result[kind][0]), "handwritten test DHT"

proc checkScan(
    c: ScanComponent,
    width, height: int,
    restart: uint16,
    band: Band,
    codes: ScanCodes,
    expected: openArray[byte],
    symbols: openArray[SymbolCount],
    label: string,
    hMax = 1,
    vMax = 1,
    ah = 0,
) =
  var
    dst = @[0x42'u8]
    counts, wanted: ScanCounts
  let kind = if band.ss == 0: hcDc else: hcAc
  for (symbol, count) in symbols:
    wanted[kind][0][symbol] = count
  counts[hcAc][1][256] = 9
  doAssert countProgressiveScan(
    [c],
    frame(width, height, hMax, vMax),
    restart,
    band.ss,
    band.se,
    ah,
    band.al,
    counts,
  ), label & " counting refused"
  doAssert counts == wanted, label & " symbol counts"
  doAssert writeProgressiveScan(
    dst,
    [c],
    frame(width, height, hMax, vMax),
    restart,
    band.ss,
    band.se,
    ah,
    band.al,
    codes,
  ), label & " writing refused"
  doAssert dst == @[0x42'u8] & @expected, label & " entropy bytes"

let
  ac = singleTable(hcAc, [0'u8, 1, 0x10, 0x11, 0xF0])
  dc = singleTable(hcDc, [0'u8, 1, 2, 3])

block pointTransforms:
  var c = plane(1)
  c.blocks[0][0] = -1
  c.blocks[0][1] = -1
  checkScan(c, 8, 8, 0, (0, 0, 1), dc, [0x2F'u8], [(1'u8, 1'i64)], "DC -1 at Al 1")
  checkScan(c, 8, 8, 0, (1, 1, 1), ac, [0x1F'u8], [(0'u8, 1'i64)], "AC -1 at Al 1")

block zeroRuns:
  let codes = singleTable(hcAc, [0'u8, 1, 0xF1, 0xE1, 0xF0, 0x11])
  let expected =
    [@[0x4F'u8], @[0x85'u8], @[0x95'u8], @[0x89'u8], @[0x90'u8, 0xBF], @[0x92'u8, 0x37]]
  for i, zeros in [15, 16, 17, 31, 32, 62]:
    let
      label = $zeros & " zeros"
      symbol = byte(((zeros mod 16) shl 4) or 1)
    var c = plane(1)
    c.blocks[0][0] = 120
    c.blocks[0][zeros + 1] = -1
    for ah in 0 .. 1:
      checkScan(
        c,
        8,
        8,
        0,
        (1, zeros + 1, 0),
        codes,
        expected[i],
        [(0xF0'u8, int64(zeros div 16)), (symbol, 1'i64)],
        label,
        ah = ah,
      )

block bandEnds:
  for ah in 0 .. 1:
    for k in [1, 63]:
      var c = plane(1)
      c.blocks[0][64 - k] = 2
      c.blocks[0][k] = -1
      for al, (entropy, symbol, context) in [
        (0x2F'u8, 1'u8, "value at band endpoint "),
        (0x1F'u8, 0'u8, "empty band after shift at "),
      ]:
        let
          band = (k, k, al)
          symbols = [(symbol, 1'i64)]
          label = context & $k
          highBit = ah * (al + 1)
        checkScan(c, 8, 8, 0, band, ac, [entropy], symbols, label, ah = highBit)
    var c = plane(1)
    c.blocks[0][6] = 1
    let
      symbols = [(1'u8, 1'i64), (0'u8, 1'i64)]
      label = "trailing zeros in upper band"
    checkScan(c, 8, 8, 0, (6, 63, 0), ac, [0x31'u8], symbols, label, ah = ah)

block eobRuns:
  var spec: HuffSpec
  spec.counts[3] = 1
  spec.counts[16] = 1
  spec.values[1] = 0xE0
  var longCodes: ScanCodes
  doAssert buildCodes(spec, longCodes[hcAc][0])
  let long = plane(32768)
  for ah, name in ["first", "refined"]:
    checkScan(
      long,
      8192,
      256,
      0,
      (1, 63, 0),
      longCodes,
      [0x20'u8, 0x00, 0xFF, 0x00, 0xFC, 0x7F],
      [(0xE0'u8, 1'i64), (0'u8, 1'i64)],
      name & " EOB run over 32767 blocks",
      ah = ah,
    )
  checkScan(
    plane(3),
    24,
    8,
    2,
    (1, 1, 0),
    ac,
    [0x4F'u8, 0xFF, 0xD0, 0x1F],
    [(0x10'u8, 1'i64), (0'u8, 1'i64)],
    "EOB run at restart",
  )
  var c = plane(2)
  c.blocks[1][1] = 1
  checkScan(
    c,
    16,
    8,
    0,
    (1, 1, 0),
    ac,
    [0x07'u8],
    [(0'u8, 1'i64), (1'u8, 1'i64)],
    "EOB run before a coefficient",
  )

block dcRestart:
  var c = plane(2)
  c.blocks[0][0] = 1
  c.blocks[1][0] = 1
  checkScan(
    c,
    16,
    8,
    1,
    (0, 0, 0),
    dc,
    [0x3F'u8, 0xFF, 0xD0, 0x3F],
    [(1'u8, 2'i64)],
    "DC predictor at restart",
  )

block dummyDc:
  var
    wide = plane(2)
    narrow = plane(1)
    dst: seq[byte] = @[]
    counts: ScanCounts
  wide.hSamp = 2
  wide.blocks[0][0] = 1
  wide.blocks[1][0] = 2048
  narrow.blocks[0][0] = 1
  let components = [wide, narrow]
  doAssert countProgressiveScan(components, frame(8, 8, 2), 0, 0, 0, 0, 0, counts),
    "dummy DC counting refused"
  doAssert counts[hcDc][0][0] == 1 and counts[hcDc][0][1] == 2, "dummy DC symbol counts"
  doAssert writeProgressiveScan(dst, components, frame(8, 8, 2), 0, 0, 0, 0, 0, dc),
    "dummy DC writing refused"
  doAssert dst == @[0x30'u8, 0x7F], "dummy DC entropy bytes"

proc checkWriteRefusal(
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    band: Band,
    codes: ScanCodes,
    label: string,
    hMax = 1,
    vMax = 1,
    ah = 0,
) =
  let prefix = @[0xFF'u8, 0xD8, 0x42]
  var dst = prefix
  doAssert not writeProgressiveScan(
    dst,
    components,
    frame(width, height, hMax, vMax),
    restart,
    band.ss,
    band.se,
    ah,
    band.al,
    codes,
  ), label & " accepted by writer"
  doAssert dst == prefix, label & " changed destination"

proc checkRefusal(
    components: openArray[ScanComponent],
    width, height: int,
    band: Band,
    codes: ScanCodes,
    label: string,
    hMax = 1,
    vMax = 1,
    ah = 0,
) =
  checkWriteRefusal(components, width, height, 0, band, codes, label, hMax, vMax, ah)
  var saved: ScanCounts
  saved[hcAc][1][256] = 9
  var counts = saved
  doAssert not countProgressiveScan(
    components,
    frame(width, height, hMax, vMax),
    0,
    band.ss,
    band.se,
    ah,
    band.al,
    counts,
  ), label & " accepted by counter"
  doAssert counts == saved, label & " changed counts"

block invalidScans:
  var c = plane(2)
  checkRefusal([], 8, 8, (0, 0, 0), dc, "empty component list")
  checkRefusal([c], 0, 8, (0, 0, 0), dc, "zero width")
  checkRefusal([c], 8, 65536, (0, 0, 0), dc, "oversized height")
  checkRefusal([c], 17, 8, (0, 0, 0), dc, "short coefficient grid")
  checkRefusal(
    [plane(1)], 8, 8, (0, 0, 0), dc, "invalid frame horizontal sampling", 5, 1
  )
  checkRefusal([c], 8, 8, (0, 0, 0), dc, "invalid frame vertical sampling", 1, -1)
  checkRefusal([plane(1)], 8, 8, (0, 0, 0), dc, "zero frame horizontal sampling", 0, 1)
  checkRefusal([plane(1)], 8, 8, (0, 0, 0), dc, "zero frame vertical sampling", 1, 0)
  checkRefusal([c], 8, 8, (0, 0, 0), dc, "oversized coefficient grid", 1, 1)
  c.hSamp = 2
  checkRefusal(
    [c], 8, 8, (0, 0, 0), dc, "horizontal sampling exceeds frame maximum", 1, 1
  )
  c.hSamp = 1
  c.vSamp = 2
  checkRefusal(
    [c], 8, 8, (0, 0, 0), dc, "vertical sampling exceeds frame maximum", 1, 1
  )
  c.vSamp = 1
  c.table = 2
  checkRefusal([c], 16, 8, (0, 0, 0), dc, "invalid Huffman slot")
  c.table = 0
  checkRefusal([c, c], 16, 8, (1, 1, 0), ac, "interleaved AC band")
  for band in [(0, 1, 0), (-1, 1, 0), (64, 64, 0), (3, 2, 0), (1, 64, 0)]:
    checkRefusal([c], 16, 8, band, ac, "invalid band " & $band)
  for al in [-1, 14]:
    checkRefusal([c], 16, 8, (0, 0, al), dc, "invalid Al " & $al)
  c.blocks[1][0] = -2048
  var allDc: ScanCodes
  doAssert buildCodes(AnnexKLumaDc, allDc[hcDc][0])
  checkRefusal([c], 16, 8, (0, 0, 0), allDc, "oversized DC category")
  c.blocks[1][1] = low(int16)
  checkRefusal([c], 16, 8, (1, 1, 0), ac, "oversized AC category")

block componentGeometry:
  for ah in 0 .. 1:
    var c = plane(1)
    c.blocks[0][1] = 1
    checkScan(
      c, 16, 16, 0, (1, 1, 0), ac, [0x3F'u8], [(1'u8, 1'i64)], "4:2:0 chroma", 2, 2, ah
    )
    checkScan(
      c, 32, 8, 0, (1, 1, 0), ac, [0x3F'u8], [(1'u8, 1'i64)], "4:1:1 chroma", 4, 1, ah
    )
    c.hSamp = 2
    c.blocks.add default(QuantizedBlock)
    checkScan(
      c,
      16,
      8,
      0,
      (1, 1, 0),
      ac,
      [0x3F'u8],
      [(1'u8, 1'i64)],
      "intermediate sampling",
      4,
      1,
      ah,
    )

block missingCodes:
  var c = plane(2)
  c.blocks[0][0] = 1
  let onlyOneDc = singleTable(hcDc, [1'u8])
  checkWriteRefusal([c], 16, 8, 1, (0, 0, 0), onlyOneDc, "missing DC code")
  var wide = plane(2)
  wide.hSamp = 2
  wide.blocks[0][0] = 1
  checkWriteRefusal(
    [wide, plane(1)], 8, 8, 0, (0, 0, 0), onlyOneDc, "missing dummy DC code", 2
  )
  let onlyOneAc = singleTable(hcAc, [1'u8])
  c.blocks[0][1] = 1
  checkWriteRefusal([c], 16, 8, 0, (1, 1, 0), onlyOneAc, "missing closing EOB code")
  c.blocks[1][1] = 1
  c.blocks[0][1] = 0
  checkWriteRefusal([c], 16, 8, 1, (1, 1, 0), onlyOneAc, "missing EOB code at restart")
  checkWriteRefusal([c], 16, 8, 0, (1, 1, 0), onlyOneAc, "missing EOB code before AC")
  c.blocks.setLen(1)
  c.blocks[0][17] = 1
  checkWriteRefusal([c], 8, 8, 0, (1, 17, 0), onlyOneAc, "missing ZRL code")
  checkWriteRefusal([c], 8, 8, 0, (17, 17, 0), default(ScanCodes), "missing AC code")
  checkWriteRefusal(
    [plane(32768)],
    8192,
    256,
    0,
    (1, 1, 0),
    singleTable(hcAc, [0'u8]),
    "missing full EOB run code",
  )

block refinementWithoutNewCoefficients:
  var c = plane(1)
  c.blocks[0][1] = 5
  c.blocks[0][2] = -7
  c.blocks[0][3] = low(int16)
  c.blocks[0][4] = -1
  checkScan(
    c,
    8,
    8,
    0,
    (1, 5, 1),
    ac,
    [0x0B'u8],
    [(0'u8, 1'i64)],
    "EOB with only corrections",
    ah = 2,
  )

block refinementCorrectionLimit:
  var c = plane(17)
  for i in 0 ..< 14:
    for k in 1 .. 63:
      c.blocks[i][k] = 3
  for k in 1 .. 55:
    c.blocks[14][k] = 3
  c.blocks[15][1] = 3
  c.blocks[16][1] = 2
  # 937 bits may wait. The 938th bit forces a run of 16, then the last
  # block's correction follows a single-block EOB. All 117 FF bytes are stuffed.
  let codes = singleTable(hcAc, [0'u8, 0x30, 0x40])
  var expected = @[0x41'u8]
  for i in 0 ..< 117:
    expected.add [0xFF'u8, 0x00]
  expected.add 0x87
  checkScan(
    c,
    136,
    8,
    0,
    (1, 63, 0),
    codes,
    expected,
    [(0x40'u8, 1'i64), (0'u8, 1'i64)],
    "EOB correction limit",
    ah = 1,
  )

block fullCorrectionBuffer:
  var c = plane(17)
  for i in 0 .. 15:
    let last = if i == 14: 55 else: 63
    for k in 1 .. last:
      c.blocks[i][k] = 2
  c.blocks[15][63] = -3
  # 937 queued bits plus 63 reach the last slot. The next block starts
  # a fresh EOB run. Only the final correction bit is one.
  let codes = singleTable(hcAc, [0'u8, 0x30, 0x40])
  var expected = newSeq[byte](127)
  expected[0] = 0x40
  expected[^2] = 0x02
  expected[^1] = 0x3F
  checkScan(
    c,
    136,
    8,
    0,
    (1, 63, 0),
    codes,
    expected,
    [(0x40'u8, 1'i64), (0'u8, 1'i64)],
    "full correction buffer",
    ah = 1,
  )

block correctionBufferGuard:
  let scan = ProgressiveBand(ss: 63, se: 63, ah: 1)
  var
    blk: QuantizedBlock
    counter: ScanPass[false]
    dst: seq[byte]
  blk[63] = 1
  for pending in [CorrectionLimit + 1, -1]:
    var
      counting, writing = EobState(pending: pending)
      writer = ScanPass[true](codes: ac, writer: initBitWriter(dst))
    let
      counted = counter.codeRefinedAc(dst, blk, scan, 0, counting)
      written = writer.codeRefinedAc(dst, blk, scan, 0, writing)
    doAssert not counted and not written, "accepted invalid correction buffer state"

block refinementRestart:
  var c = plane(3)
  c.blocks[0][1] = 3
  c.blocks[0][2] = -2
  c.blocks[1][1] = -2
  c.blocks[1][2] = 3
  c.blocks[2][1] = -1
  checkScan(
    c,
    24,
    8,
    2,
    (1, 3, 0),
    ac,
    [0x49'u8, 0xFF, 0xD0, 0x21],
    [(0x10'u8, 1'i64), (1'u8, 1'i64), (0'u8, 1'i64)],
    "restart with pending corrections",
    ah = 1,
  )

block refinementZeroRuns:
  for zeros in [16, 32]:
    let
      newAt = zeros + 3
      tailAt = newAt + (48 - zeros) + 1
      expected =
        if zeros == 16:
          [0x92'u8, 0x0F]
        else:
          [0x98'u8, 0x21]
    var c = plane(1)
    c.blocks[0][1] = 3
    c.blocks[0][18] = -2
    c.blocks[0][newAt] = -1
    c.blocks[0][tailAt] = 3
    checkScan(
      c,
      8,
      8,
      0,
      (1, tailAt, 0),
      ac,
      expected,
      [(0xF0'u8, int64(zeros div 16)), (1'u8, 1'i64), (0'u8, 1'i64)],
      $zeros & " zeros before the last new coefficient",
      ah = 1,
    )

block refinementDummyDc:
  var
    wide = plane(4)
    highDc = plane(1)
  wide.hSamp = 2
  wide.vSamp = 2
  wide.blocks[0][0] = -1
  highDc.blocks[0][0] = 2
  highDc.table = 1
  let components = [wide, plane(1), highDc, plane(1)]
  for n in 2 .. 4:
    var
      dst: seq[byte] = @[]
      counts: ScanCounts
    counts[hcDc][0][0] = 8
    doAssert countProgressiveScan(
      components.toOpenArray(0, n - 1), frame(8, 8, 2, 2), 0, 0, 0, 2, 1, counts
    ), "dummy refined DC counting refused"
    doAssert counts == default(ScanCounts), "DC refinement uses no Huffman codes"
    doAssert writeProgressiveScan(
      dst,
      components.toOpenArray(0, n - 1),
      frame(8, 8, 2, 2),
      0,
      0,
      0,
      2,
      1,
      default(ScanCodes),
    ), "dummy refined DC writing refused"
    doAssert dst == @[byte(if n == 4: 0xF5 else: 0xF7)],
      "dummy refined DC entropy bytes"

block refinementRefusals:
  var c = plane(2)
  for ah in [-1, 2]:
    checkRefusal([c], 16, 8, (1, 1, 0), ac, "invalid Ah " & $ah, ah = ah)
  checkRefusal([c], 16, 8, (1, 1, 13), ac, "Ah exceeds 13", ah = 14)
  checkRefusal([c, c], 16, 8, (1, 1, 0), ac, "interleaved refined AC band", ah = 1)
  checkRefusal([c], 8, 8, (1, 1, 0), ac, "oversized refined coefficient grid", ah = 1)
  let onlyOneAc = singleTable(hcAc, [1'u8])
  c.blocks[0][1] = 3
  c.blocks[1][1] = 1
  checkWriteRefusal(
    [c],
    16,
    8,
    1,
    (1, 1, 0),
    onlyOneAc,
    "missing refinement EOB code at restart",
    ah = 1,
  )
  checkWriteRefusal(
    [c], 16, 8, 0, (1, 1, 0), onlyOneAc, "missing refinement EOB code before AC", ah = 1
  )
  c.blocks[0][1] = 1
  c.blocks[1][1] = 3
  checkWriteRefusal(
    [c], 16, 8, 0, (1, 1, 0), onlyOneAc, "missing closing refinement EOB code", ah = 1
  )
  c.blocks.setLen(1)
  c.blocks[0][1] = 0
  c.blocks[0][17] = 1
  checkWriteRefusal(
    [c], 8, 8, 0, (1, 17, 0), onlyOneAc, "missing refinement ZRL code", ah = 1
  )
  checkWriteRefusal(
    [c], 8, 8, 0, (17, 17, 0), default(ScanCodes), "missing new refinement code", ah = 1
  )

block refinementReserve:
  # All-ones codes stress byte stuffing beyond what a legal DHT can reach.
  # The last block starts with seven carry bits and emits both EOB runs.
  var
    c = plane(32768)
    codes: ScanCodes
  for symbol in [0'u8, 1, 0xE0]:
    codes[hcAc][0].entries[symbol] = HuffCode(bits: 0xFFFF, length: 16)
  for k in 1 .. 63:
    c.blocks[0][k] = 1
    c.blocks[^1][k] = 1
  c.blocks[^1][63] = 3
  for i in 1 .. 14:
    for k in 1 .. 63:
      c.blocks[i][k] = 3
  for k in 1 .. 55:
    c.blocks[15][k] = 3
  var expected: seq[byte] = @[]
  for i in 0 ..< 389:
    if i == 137:
      expected.add 0xF7
    else:
      expected.add [0xFF'u8, 0x00]
  checkScan(
    c,
    8192,
    256,
    0,
    (1, 63, 0),
    codes,
    expected,
    [(1'u8, 125'i64), (0xE0'u8, 1'i64), (0'u8, 1'i64)],
    "maximum refined block",
    ah = 1,
  )

block fixtures:
  var stats, libjpeg: FixtureStats
  template accumulate(total: var FixtureStats, scan: FixtureStats) =
    total.first += scan.first
    total.refined += scan.refined
    total.tables += scan.tables
    total.omitted += scan.omitted

  for f in fixtures():
    let data = fixture(f.name)
    let progressive = data[sofAt(data) + 1] == 0xC2
    doAssert progressive == isProgressive(f.name), "fixture SOF " & f.name
    if progressive:
      let scan = compareFixture(f.name, data)
      accumulate(stats, scan)
      if not f.name.startsWith("enc_"):
        accumulate(libjpeg, scan)
  for name in ["enc_prog_many_scans_8x8", "enc_prog_deep_scans_8x8"]:
    let scan = compareFixture(name, fixture(name))
    accumulate(stats, scan)
  doAssert stats.first == 374, "number of first scans compared"
  doAssert stats.refined == 1147, "number of refinement scans compared"
  doAssert stats.omitted == 35, "number of synthetic DC scans omitted"
  doAssert libjpeg.first == 134, "number of libjpeg first scans compared"
  doAssert libjpeg.refined == 134, "number of libjpeg refinement scans compared"
  doAssert libjpeg.omitted == 0, "all libjpeg scans compared"
  doAssert libjpeg.tables == 262, "number of optimal Huffman tables compared"
