## Flipped an Annex K code bit, bypassed each DHT refusal, removed stuffing,
## changed restart numbering and padding, and bypassed each growth check.

import std/[assertions, importutils]
import nimJPEGio/[bitwriter, huffcode]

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
  doAssert dst.len == 1030, "buffer did not double"
  w.finish(dst)
  doAssert dst.len == 403 and dst[0 .. 2] == @[17'u8, 23, 42], "trim or prefix"
  for i in 0 ..< 200:
    doAssert dst[3 + 2 * i] == 0xFF and dst[4 + 2 * i] == 0,
      "growth disturbed entropy bytes"

block oversize:
  # Inject the cursor to exercise the native integer limit without allocating it.
  privateAccess(BitWriter)
  var w = BitWriter(used: high(int) - 1)
  var dst: seq[byte]
  doAssertRaises AssertionDefect:
    w.reserveBlock(dst)
