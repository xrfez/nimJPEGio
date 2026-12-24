## Flipped an Annex K code bit, bypassed each DHT refusal, removed stuffing,
## changed restart numbering and padding, and bypassed each growth check.
## Bypassed scan geometry and symbol checks, altered restart boundaries and DC
## reset, used zero DC for dummy blocks, and changed run and EOB handling.
## Grew the spare by the caller's whole buffer, accepted 11 blocks in an
## interleaved MCU, removed writeRestart's four-byte reserve, and counted
## padded blocks in a non-interleaved scan.
## Included DC in the AC mask, skipped coefficient 63 and emitted EOB after a full block.
## Skipped each byte-output room check, batched short tails and FF bytes, delayed
## a full word, flushed an empty tail and kept a bit from a zero-length input.
## Left the reserve one byte short and omitted queued bytes from block and restart room.
## Removed the mask of already written bits in flushBits.

import std/[assertions, importutils, random]
import nimJPEGio except addSegment
import nimJPEGio/[bitwriter, huffcode, scanwriter]

type CodeLiteral = tuple[symbol, length, bits: int]

proc checkCodes(spec: HuffSpec, witnesses: openArray[CodeLiteral], total: int) =
  var codes: HuffCodes
  doAssert buildCodes(spec, codes), "valid Annex K table refused"
  for (symbol, length, bits) in witnesses:
    doAssert codes[byte(symbol)] == HuffCode(length: uint8(length), bits: uint16(bits)),
      "Annex K code differs at symbol " & $symbol
  var count = 0
  for symbol in low(byte) .. high(byte):
    let code = codes[symbol]
    if code.length != 0:
      inc count
      doAssert int(code.bits) < (1 shl code.length) - 1, "all-ones or oversized code"
      for other in low(byte) .. high(byte):
        let candidate = codes[other]
        if other != symbol and candidate.length >= code.length:
          doAssert candidate.bits shr (candidate.length - code.length) != code.bits,
            "code is a prefix of another symbol"
  doAssert count == total, "wrong number of Annex K symbols"

block annexK:
  # First code of each occupied length and the final code of the AC tables.
  checkCodes(
    AnnexKLumaDc,
    [
      (0x00, 2, 0x0),
      (0x01, 3, 0x2),
      (0x06, 4, 0xE),
      (0x07, 5, 0x1E),
      (0x08, 6, 0x3E),
      (0x09, 7, 0x7E),
      (0x0A, 8, 0xFE),
      (0x0B, 9, 0x1FE),
    ],
    12,
  )
  checkCodes(
    AnnexKChromaDc,
    [
      (0x00, 2, 0x0),
      (0x03, 3, 0x6),
      (0x04, 4, 0xE),
      (0x05, 5, 0x1E),
      (0x06, 6, 0x3E),
      (0x07, 7, 0x7E),
      (0x08, 8, 0xFE),
      (0x09, 9, 0x1FE),
      (0x0A, 10, 0x3FE),
      (0x0B, 11, 0x7FE),
    ],
    12,
  )
  checkCodes(
    AnnexKLumaAc,
    [
      (0x01, 2, 0x0),
      (0x03, 3, 0x4),
      (0x00, 4, 0xA),
      (0x05, 5, 0x1A),
      (0x31, 6, 0x3A),
      (0x06, 7, 0x78),
      (0x07, 8, 0xF8),
      (0x14, 9, 0x1F6),
      (0x08, 10, 0x3F6),
      (0x15, 11, 0x7F6),
      (0x24, 12, 0xFF4),
      (0x82, 15, 0x7FC0),
      (0x09, 16, 0xFF82),
      (0xFA, 16, 0xFFFE),
    ],
    162,
  )
  checkCodes(
    AnnexKChromaAc,
    [
      (0x00, 2, 0x0),
      (0x02, 3, 0x4),
      (0x03, 4, 0xA),
      (0x04, 5, 0x18),
      (0x06, 6, 0x38),
      (0x07, 7, 0x78),
      (0x13, 8, 0xF6),
      (0x08, 9, 0x1F4),
      (0x09, 10, 0x3F6),
      (0x15, 11, 0x7F6),
      (0x0A, 12, 0xFF4),
      (0xE1, 14, 0x3FE0),
      (0x25, 15, 0x7FC2),
      (0x17, 16, 0xFF88),
      (0xFA, 16, 0xFFFE),
    ],
    162,
  )

block invalidSpecs:
  var codes: HuffCodes
  doAssert buildCodes(AnnexKLumaDc, codes)
  let original = codes
  var spec: HuffSpec
  spec.counts[1] = 2
  spec.values[1] = 1
  doAssert not buildCodes(spec, codes), "spec assigned an all-ones code"
  spec.counts[1] = 3
  spec.values[2] = 2
  doAssert not buildCodes(spec, codes), "oversubscribed spec accepted"
  spec.counts[1] = 0
  spec.counts[15] = 2
  spec.counts[16] = 255
  for i in 0 .. 255:
    spec.values[i] = byte(i)
  doAssert not buildCodes(spec, codes), "spec with more than 256 symbols accepted"
  spec.counts[15] = 0
  spec.values[1] = 0
  doAssert not buildCodes(spec, codes), "duplicate symbol accepted"
  doAssert codes == original, "invalid spec changed previous codes"

block stuffing:
  var dst = @[0xFF'u8, 0xD8]
  var w = initBitWriter(dst)
  w.reserveBlock(dst)
  w.putBits(dst, 0b101, 3)
  w.putBits(dst, 0x1FFF, 13)
  w.putBits(dst, 0b1011111, 3)
  w.finish(dst)
  doAssert dst == @[0xFF'u8, 0xD8, 0xBF, 0xFF, 0, 0xFF, 0],
    "cross-byte packing, masking, stuffing or final one-bit padding"

block restartBytes:
  var dst: seq[byte]
  var w = initBitWriter(dst)
  for i in 0 .. 9:
    w.reserveBlock(dst)
    w.putBits(dst, 0, 1)
    w.writeRestart(dst, i)
  w.finish(dst)
  doAssert dst ==
    @[
      0x7F'u8, 0xFF, 0xD0, 0x7F, 0xFF, 0xD1, 0x7F, 0xFF, 0xD2, 0x7F, 0xFF, 0xD3, 0x7F,
      0xFF, 0xD4, 0x7F, 0xFF, 0xD5, 0x7F, 0xFF, 0xD6, 0x7F, 0xFF, 0xD7, 0x7F, 0xFF,
      0xD0, 0x7F, 0xFF, 0xD1,
    ], "restart markers must be raw, cyclic and byte-aligned"

block restartEmpty:
  var empty: seq[byte]
  var restart = initBitWriter(empty)
  restart.writeRestart(empty, 0)
  restart.finish(empty)
  doAssert empty == @[0xFF'u8, 0xD0], "empty restart or finish"

block growth:
  var dst = @[17'u8, 23, 42]
  var w = initBitWriter(dst)
  w.reserveBlock(dst)
  doAssert dst.len == 515, "initial block reserve"
  w.reserveBlock(dst)
  doAssert dst.len == 515, "reserve grew despite a whole block of space"
  for i in 1 .. 100:
    w.putBits(dst, 0xFFFF, 16)
  w.reserveBlock(dst)
  doAssert dst.len == 403 + BlockReserve, "spare grew by more than one block"
  w.finish(dst)
  doAssert dst.len == 403 and dst[0 .. 2] == @[17'u8, 23, 42], "trim or prefix"
  for i in 0 ..< 200:
    doAssert dst[3 + 2 * i] == 0xFF and dst[4 + 2 * i] == 0,
      "growth disturbed entropy bytes"

block largePrefix:
  const n = 1 shl 20
  var prefixed = newSeq[byte](n)
  for i in 0 ..< n:
    prefixed[i] = byte(i)
  var wide = initBitWriter(prefixed)
  wide.reserveBlock(prefixed)
  doAssert prefixed.len == n + BlockReserve, "large prefix enlarged the spare"
  for i in 0 ..< n:
    doAssert prefixed[i] == byte(i), "large prefix was not kept"

block oversize:
  # Inject the cursor to exercise the native integer limit without allocating it.
  privateAccess(BitWriter)
  var w = BitWriter(used: high(int) - 1)
  var dst: seq[byte]
  doAssertRaises AssertionDefect:
    w.reserveBlock(dst)

const Specs =
  [hcDc: [AnnexKLumaDc, AnnexKChromaDc], hcAc: [AnnexKLumaAc, AnnexKChromaAc]]

proc annexCodes(): ScanCodes =
  for kind in HuffClass:
    for slot in 0 .. 1:
      doAssert buildCodes(Specs[kind][slot], result[kind][slot])

proc addWord(dst: var seq[byte], value: int) =
  dst.add byte(value shr 8)
  dst.add byte(value and 255)

proc addSegment(dst: var seq[byte], marker: byte, body: openArray[byte]) =
  dst.add [0xFF'u8, marker]
  dst.addWord(body.len + 2)
  dst.add body

proc jpegPrefix(
    components: openArray[ScanComponent], width, height: int, restart: uint16
): seq[byte] =
  result = @[0xFF'u8, 0xD8]
  var quant: array[65, byte]
  for i in 1 .. 64:
    quant[i] = 1
  result.addSegment(0xDB, quant)
  var sof = @[8'u8]
  sof.addWord(height)
  sof.addWord(width)
  sof.add byte(components.len)
  for i, c in components:
    sof.add [byte(i + 1), byte(16 * c.hSamp + c.vSamp), 0]
  result.addSegment(0xC0, sof)
  for kind in HuffClass:
    for slot in 0 .. 1:
      let spec = Specs[kind][slot]
      var body = @[byte(16 * ord(kind) + slot)]
      var count = 0
      for n in spec.counts:
        body.add n
        count += int(n)
      body.add spec.values.toOpenArray(0, count - 1)
      result.addSegment(0xC4, body)
  result.addSegment(0xDD, [byte(restart shr 8), byte(restart and 255)])
  var sos = @[byte(components.len)]
  for i, c in components:
    sos.add [byte(i + 1), byte(17 * c.table)]
  sos.add [0'u8, 63, 0]
  result.addSegment(0xDA, sos)

type EntropyReader = object
  pos, available: int
  current: byte
  counts: ScanCounts

proc bits(r: var EntropyReader, data: openArray[byte], n: int): int =
  for i in 0 ..< n:
    if r.available == 0:
      doAssert r.pos < data.len, "truncated entropy"
      r.current = data[r.pos]
      inc r.pos
      if r.current == 0xFF:
        doAssert r.pos < data.len and data[r.pos] == 0, "missing stuffing byte"
        inc r.pos
      r.available = 8
    dec r.available
    result = 2 * result + int((r.current shr r.available) and 1)

proc symbol(
    r: var EntropyReader, data: openArray[byte], kind: HuffClass, slot: int
): int =
  # Track the prefix's rank among codes not claimed by shorter symbols.
  let spec = Specs[kind][slot]
  var rank, first: int
  for n in spec.counts:
    rank = rank * 2 + r.bits(data, 1)
    if rank < int(n):
      result = int(spec.values[first + rank])
      inc r.counts[kind][slot][result]
      return
    rank -= int(n)
    first += int(n)
  doAssert false, "invalid entropy code"

proc amplitude(r: var EntropyReader, data: openArray[byte], n: int): int =
  let bits = r.bits(data, n)
  if n != 0 and bits < (1 shl (n - 1)):
    result = bits + 1 - (1 shl n)
  else:
    result = bits

proc readBlock(
    r: var EntropyReader, data: openArray[byte], pred: var int16, slot: int
): QuantizedBlock =
  let size = r.symbol(data, hcDc, slot)
  pred = int16(int(pred) + r.amplitude(data, size))
  result[0] = pred
  var next = 1
  while next < 64:
    let rs = r.symbol(data, hcAc, slot)
    case rs
    of 0:
      break
    of 0xF0:
      next += 16
      doAssert next < 64, "ZRL in trailing zeros"
    else:
      next += rs div 16
      doAssert next < 64, "AC run exceeds block"
      result[next] = int16(r.amplitude(data, rs mod 16))
      inc next

proc alignOnes(r: var EntropyReader, data: openArray[byte]) =
  let left = r.available
  doAssert r.bits(data, left) == (1 shl left) - 1, "expected one-bit scan padding"

proc checkRestart(r: var EntropyReader, data: openArray[byte], index: int) =
  r.alignOnes(data)
  doAssert r.pos + 2 <= data.len, "restart marker missing"
  doAssert data[r.pos] == 0xFF and data[r.pos + 1] == byte(0xD0 + index mod 8),
    "wrong restart marker"
  r.pos += 2

type
  ExpectedBlock = object
    component: int
    index: int ## Negative for a dummy block.

  ScanFixture = object
    components: seq[ScanComponent]
    mcus: seq[seq[ExpectedBlock]]

func blocksWide(pixels, sampling, largest: int): int =
  (pixels * sampling + 8 * largest - 1) div (8 * largest)

proc fixture(width, height, n, h, v: int): ScanFixture =
  let frameCols = (width + 8 * h - 1) div (8 * h)
  let frameRows = (height + 8 * v - 1) div (8 * v)
  for c in 0 ..< n:
    let
      ch = if c == 0: h else: 1
      cv = if c == 0: v else: 1
      count = frameCols * ch * frameRows * cv
    result.components.add ScanComponent(
      hSamp: ch,
      vSamp: cv,
      table: ord(n == 3 and c > 0),
      blocks: newSeq[QuantizedBlock](count),
    )
  if n == 1:
    for y in 0 ..< blocksWide(height, 1, 1):
      for x in 0 ..< blocksWide(width, 1, 1):
        result.mcus.add @[ExpectedBlock(index: y * frameCols * h + x)]
  else:
    for m in 0 ..< frameCols * frameRows:
      var positions: seq[ExpectedBlock] = @[]
      for c, component in result.components:
        let
          ch = component.hSamp
          cv = component.vSamp
          row = (m div frameCols) * cv
          col = (m mod frameCols) * ch
        for k in 0 ..< ch * cv:
          let
            y = row + k div ch
            x = col + k mod ch
            pos = y * frameCols * ch + x
          if y < blocksWide(height, cv, v) and x < blocksWide(width, ch, h):
            positions.add ExpectedBlock(component: c, index: pos)
          else:
            positions.add ExpectedBlock(component: c, index: -1)
            result.components[c].blocks[pos][0] = low(int16)
      result.mcus.add positions

proc checkScan(
    f: ScanFixture, width, height: int, restart: uint16, codes: ScanCodes
): ScanCounts =
  var data: seq[byte]
  doAssert writeScan(data, f.components, width, height, restart, codes),
    "emit pass refused"
  doAssert countScan(f.components, width, height, restart, result), "count pass refused"
  var reader: EntropyReader
  var pred: array[4, int16]
  for i, mcu in f.mcus:
    if restart != 0 and i > 0 and i mod int(restart) == 0:
      reader.checkRestart(data, i div int(restart) - 1)
      pred = default(typeof(pred))
    for position in mcu:
      let c = position.component
      let previous = pred[c]
      let actual = reader.readBlock(data, pred[c], f.components[c].table)
      if position.index < 0:
        var dummy: QuantizedBlock
        dummy[0] = previous
        doAssert actual == dummy, "dummy must reuse this component's last DC"
      else:
        doAssert actual == f.components[c].blocks[position.index],
          "coefficient round trip"
  reader.alignOnes(data)
  doAssert reader.pos == data.len, "entropy has extra bytes"
  doAssert reader.counts == result, "count pass differs from emitted symbols"

proc flatSample(c, x, y: int): int =
  if c == 0:
    17 + 13 * x + 23 * y
  else:
    70 + 31 * c

proc checkFlat(width, height, n, h, v: int, restart: uint16, codes: ScanCodes) =
  var f = fixture(width, height, n, h, v)
  for mcu in f.mcus:
    for p in mcu:
      if p.index >= 0:
        let c = p.component
        let stride = ((width + 8 * h - 1) div (8 * h)) * f.components[c].hSamp
        let sample = flatSample(c, p.index mod stride, p.index div stride)
        f.components[c].blocks[p.index][0] = int16(8 * (sample - 128))
  var jpeg = jpegPrefix(f.components, width, height, restart)
  doAssert writeScan(jpeg, f.components, width, height, restart, codes),
    "DC-only scan refused"
  jpeg.add [0xFF'u8, 0xD9]
  var pixels = newSeq[byte](width * height * n)
  let decoded = decodeJpeg(jpeg, pixels, JpegOptions(output: joStored))
  doAssert decoded.status == jsOk, "DC-only JPEG decode: " & $decoded.status
  doAssert decoded.written == pixels.len
  for y in 0 ..< height:
    for x in 0 ..< width:
      for c in 0 ..< n:
        doAssert int(pixels[(y * width + x) * n + c]) == flatSample(c, x div 8, y div 8),
          "DC-only sample differs"

let codes = annexCodes()

block sequentialScans:
  var rng = initRand(4389)
  for n in [1, 3, 4]:
    for (h, v) in [(1, 1), (2, 1), (2, 2)]:
      for (width, height, restart) in [(1, 1, 0'u16), (17, 9, 2'u16), (33, 17, 1'u16)]:
        checkFlat(width, height, n, h, v, restart, codes)
        var f = fixture(width, height, n, h, v)
        for mcu in f.mcus:
          for p in mcu:
            if p.index >= 0:
              var blk: QuantizedBlock
              blk[0] = int16(rng.rand(-1024 .. 1016))
              for k in 1 .. 63:
                if rng.rand(3) != 0 or p.index == 0:
                  blk[k] = int16(rng.rand(-1023 .. 1023))
              f.components[p.component].blocks[p.index] = blk
        discard checkScan(f, width, height, restart, codes)

type ReferenceWriter = object
  data: seq[byte]
  current: byte
  pending: int

proc writeBits(w: var ReferenceWriter, value: uint32, n: int) =
  for i in countdown(n - 1, 0):
    w.current = (w.current shl 1) or byte((value shr i) and 1)
    inc w.pending
    if w.pending == 8:
      w.data.add w.current
      if w.current == 0xFF:
        w.data.add 0
      w.current = 0
      w.pending = 0

proc padOnes(w: var ReferenceWriter) =
  if w.pending != 0:
    w.writeBits(0x7F, 8 - w.pending)

block wordPacking:
  for ffAt in -1 .. 3:
    var word = 0x12345678'u32
    if ffAt >= 0:
      word = word or (0xFF'u32 shl (8 * ffAt))
    var dst = @[0x91'u8]
    var writer = initBitWriter(dst)
    writer.reserveBlock(dst)
    writer.putBits(dst, word shr 27, 5)
    writer.putBits(dst, word, 27)
    var reference = ReferenceWriter(data: @[0x91'u8])
    reference.writeBits(word, 32)
    doAssert dst[0 ..< reference.data.len] == reference.data,
      "four-byte group differs before finish at FF position " & $ffAt
    writer.finish(dst)
    doAssert dst == reference.data, "four-byte group changed at finish"

block bitSequences:
  var rng = initRand(18271)
  for trial in 0 ..< 2048:
    var dst = @[0xA7'u8, 0x39]
    var writer = initBitWriter(dst)
    var reference = ReferenceWriter(data: @[0xA7'u8, 0x39])
    writer.reserveBlock(dst)
    for i in 0 ..< 24:
      let
        n = rng.rand(1 .. 16)
        m = rng.rand(0 .. 11)
        value =
          case rng.rand(3)
          of 0:
            high(uint32)
          of 1:
            high(uint32) xor (1'u32 shl rng.rand(31))
          else:
            rng.next().uint32
      writer.putBits(dst, value, n + m)
      writer.putBits(dst, high(uint32), 0)
      reference.writeBits(value shr m, n)
      reference.writeBits(value, m)
      if i mod 7 == 6:
        let index = trial + i div 7
        writer.writeRestart(dst, index)
        reference.padOnes()
        reference.data.add [0xFF'u8, byte(0xD0 + index mod 8)]
    writer.finish(dst)
    reference.padOnes()
    doAssert dst == reference.data,
      "packing, padding or restart differs in sequence " & $trial

block oneByteShort:
  for (word, needed) in [(0x12345678'u32, 4), (0x1234FF78'u32, 5)]:
    var bytes: array[8, byte]
    var writer = initBitWriter([])
    writer.putBits(bytes, word shr 27, 5)
    # Keep real storage past the end of the view for the unchecked mutation.
    doAssertRaises AssertionDefect:
      writer.putBits(bytes.toOpenArray(0, needed - 2), word, 27)
    doAssert bytes == default(typeof(bytes)), "short write reached the destination"

  var dst = @[0xA7'u8]
  let writer = initBitWriter(dst)
  dst.setLen(BlockReserve)
  writer.reserveBlock(dst)
  doAssert dst.len == 1 + BlockReserve, "reserve must grow with one byte short"

block bufferedReserve:
  var dst = @[0xA7'u8]
  var writer = initBitWriter(dst)
  writer.reserveBlock(dst)
  writer.putBits(dst, 0xFF_FFFF, 24)
  writer.reserveBlock(dst)
  doAssert dst.len == 1 + BlockReserve + 6, "block reserve missed buffered bytes"

block bufferedRestart:
  var dst = @[0xA7'u8]
  var writer = initBitWriter(dst)
  writer.reserveBlock(dst)
  writer.putBits(dst, 0x7FF_FFFF, 27)
  writer.putBits(dst, 0xF, 4)
  dst.setLen(10) # Prefix, eight stuffed bytes and room for one marker byte.
  writer.writeRestart(dst, 8)
  writer.finish(dst)
  doAssert dst == @[0xA7'u8, 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0xD0],
    "restart with a full stuffed tail and one byte short"

block flushAfterFullWord:
  # Forty one-bits leave one byte waiting after the first four are written.
  let entropy = @[0xFF'u8, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0]

  block restart:
    let expected = entropy & @[0xFF'u8, 0xD0]
    var writer = initBitWriter([])
    var dst = newSeq[byte](expected.len)
    writer.putBits(dst, 0x7FF_FFFF, 27)
    writer.putBits(dst, 0x1FFF, 13)
    writer.writeRestart(dst, 0)
    doAssert dst == expected, "stuffed tail after a full word at restart"

  block finish:
    var writer = initBitWriter([])
    var dst = newSeq[byte](entropy.len)
    writer.putBits(dst, 0x7FF_FFFF, 27)
    writer.putBits(dst, 0x1FFF, 13)
    writer.finish(dst)
    doAssert dst == entropy, "stuffed tail after a full word at finish"

proc writeCoefficient(w: var ReferenceWriter, table: HuffCodes, value, run: int) =
  var magnitude = abs(value)
  var size = 0
  while magnitude != 0:
    magnitude = magnitude div 2
    inc size
  let code = table[byte(run * 16 + size)]
  w.writeBits(uint32(code.bits), int(code.length))
  let amplitude =
    if value < 0:
      (1 shl size) - 1 + value
    else:
      value
  w.writeBits(uint32(amplitude), size)

proc writeReferenceBlock(w: var ReferenceWriter, blk: QuantizedBlock, previous: int16) =
  w.writeCoefficient(codes[hcDc][0], int(blk[0]) - int(previous), 0)
  let ac = codes[hcAc][0]
  var zeros = 0
  for k in 1 .. 63:
    if blk[k] == 0:
      inc zeros
    else:
      while zeros >= 16:
        w.writeCoefficient(ac, 0, 15)
        zeros -= 16
      w.writeCoefficient(ac, int(blk[k]), zeros)
      zeros = 0
  if zeros != 0:
    w.writeCoefficient(ac, 0, 0)

block zeroRuns:
  const width = 64 * 8
  var f = fixture(width, 8, 1, 1, 1)
  for k in 1 .. 63:
    f.components[0].blocks[k][k] = (if k mod 2 == 0: 1023'i16 else: -1023'i16)
  f.components[0].blocks[1][0] = -1024
  f.components[0].blocks[2][0] = 1023
  var reference: ReferenceWriter
  var previous: int16
  for blk in f.components[0].blocks:
    reference.writeReferenceBlock(blk, previous)
    previous = blk[0]
  reference.padOnes()
  var data: seq[byte]
  doAssert writeScan(data, f.components, width, 8, 0, codes), "emit pass refused"
  doAssert data == reference.data, "zero-run scan differs from bit-by-bit writer"
  let counts = checkScan(f, width, 8, 0, codes)
  doAssert counts[hcAc][0][0xF0] == 93, "wrong number of ZRL symbols"
  doAssert counts[hcAc][0][0] == 63, "wrong number of EOB symbols"

proc checkRefusal(
    components: openArray[ScanComponent],
    width, height: int,
    codes: ScanCodes,
    message: string,
) =
  var dst = @[0xFF'u8, 0xD8, 42]
  doAssert not writeScan(dst, components, width, height, 0, codes), message & " emit"
  doAssert dst == @[0xFF'u8, 0xD8, 42], "refused scan changed destination"
  var counts: ScanCounts
  counts[hcAc][1][256] = 31
  doAssert not countScan(components, width, height, 0, counts), message & " count"
  doAssert counts[hcAc][1][256] == 31 and counts[hcDc][0][0] == 0,
    "refused scan changed counts"

block mcuBlocks:
  # T.81 B.2.3: 10 blocks in an interleaved MCU are allowed, 11 are not.
  let ten = [
    ScanComponent(hSamp: 3, vSamp: 3, table: 0, blocks: newSeq[QuantizedBlock](9)),
    ScanComponent(hSamp: 1, vSamp: 1, table: 1, blocks: newSeq[QuantizedBlock](1)),
  ]
  var accepted: seq[byte]
  doAssert writeScan(accepted, ten, 8, 8, 0, codes), "10 blocks an MCU refused"
  var tenCounts: ScanCounts
  doAssert countScan(ten, 8, 8, 0, tenCounts), "10 blocks an MCU refused"
  let eleven = [
    ScanComponent(hSamp: 3, vSamp: 3, table: 0, blocks: newSeq[QuantizedBlock](9)),
    ScanComponent(hSamp: 1, vSamp: 2, table: 1, blocks: newSeq[QuantizedBlock](2)),
  ]
  checkRefusal(eleven, 8, 8, codes, "11 blocks an MCU")
  let alone = [ScanComponent(hSamp: 4, vSamp: 4, blocks: newSeq[QuantizedBlock](16))]
  var single: seq[byte]
  doAssert writeScan(single, alone, 8, 8, 0, codes), "non-interleaved 4x4 refused"
  var singleCounts: ScanCounts
  doAssert countScan(alone, 8, 8, 0, singleCounts) and singleCounts[hcDc][0][0] == 1,
    "non-interleaved 4x4 must count one DC symbol"

block invalidScans:
  var f = fixture(16, 8, 1, 1, 1)
  checkRefusal([], 16, 8, codes, "empty component list")
  for axis in [low(int), 0, 65536, high(int)]:
    checkRefusal(f.components, axis, 8, codes, "invalid width")
    checkRefusal(f.components, 16, axis, codes, "invalid height")
  f.components[0].hSamp = 0
  checkRefusal(f.components, 16, 8, codes, "invalid horizontal sampling")
  f.components[0].hSamp = 1
  f.components[0].vSamp = 0
  checkRefusal(f.components, 16, 8, codes, "invalid vertical sampling")
  f.components[0].vSamp = 1
  f.components[0].table = 2
  checkRefusal(f.components, 16, 8, codes, "invalid table slot")
  f.components[0].table = 0
  f.components[0].blocks[0][0] = 1
  for dc in [-2047'i16, 2049, low(int16), high(int16)]:
    f.components[0].blocks[1][0] = dc
    checkRefusal(f.components, 16, 8, codes, "oversized DC difference")
  f.components[0].blocks[1][0] = -2046
  for ac in [-1024'i16, 1024, low(int16), high(int16)]:
    f.components[0].blocks[1][63] = ac
    checkRefusal(f.components, 16, 8, codes, "oversized AC coefficient")
  f.components[0].blocks[1][63] = 1023
  discard checkScan(f, 16, 8, 0, codes)
  f.components[0].blocks[1][0] = 2048
  f.components[0].blocks[1][63] = -1023
  discard checkScan(f, 16, 8, 0, codes)
  f.components[0].blocks.setLen(1)
  checkRefusal(f.components, 16, 8, codes, "short coefficient grid")

proc checkMissing(blk: QuantizedBlock, spec: HuffSpec, message: string) =
  var f = fixture(8, 8, 1, 1, 1)
  f.components[0].blocks[0] = blk
  var incomplete = codes
  doAssert buildCodes(spec, incomplete[hcAc][0])
  var dst = @[29'u8]
  doAssert not writeScan(dst, f.components, 8, 8, 0, incomplete), message
  doAssert dst == @[29'u8], "missing code changed destination"

block missingCodes:
  var
    blk: QuantizedBlock
    spec: HuffSpec
  checkMissing(blk, spec, "missing EOB code accepted")
  spec.counts[2] = 1 # EOB
  blk[1] = 1
  checkMissing(blk, spec, "missing AC value code accepted")
  spec.counts[2] = 2 # EOB and category 1
  spec.values[1] = 1
  blk[1] = 0
  blk[17] = 1
  checkMissing(blk, spec, "missing ZRL code accepted")
  let f = fixture(8, 8, 1, 1, 1)
  var incomplete = codes
  incomplete[hcDc][0] = default(HuffCodes)
  var dst = @[29'u8]
  doAssert not writeScan(dst, f.components, 8, 8, 0, incomplete),
    "missing DC code accepted"
  doAssert dst == @[29'u8], "missing code changed destination"
