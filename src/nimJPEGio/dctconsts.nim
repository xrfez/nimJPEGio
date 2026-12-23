## Fixed-point weights for the 8x8 integer DCT, scaled by 2^13.
## A name holds the first digits of its weight: `F0298` is 0.298631336 * 2^13, `F1175`
## is 1.175875602 * 2^13.

{.push raises: [].}

func fix13(billionths: int64): int64 {.compileTime.} =
  (billionths * 8192 + 500_000_000) div 1_000_000_000

const
  F0298* = fix13(298_631_336)
  F0390* = fix13(390_180_644)
  F0541* = fix13(541_196_100)
  F0765* = fix13(765_366_865)
  F0899* = fix13(899_976_223)
  F1175* = fix13(1_175_875_602)
  F1501* = fix13(1_501_321_110)
  F1847* = fix13(1_847_759_065)
  F1961* = fix13(1_961_570_560)
  F2053* = fix13(2_053_119_869)
  F2562* = fix13(2_562_915_447)
  F3072* = fix13(3_072_711_026)
