## Changed the quality split and rounding, removed each clamp bound, and
## rounded the scale before applying it, and changed the defaults and size-status text.

import std/assertions
import nimJPEGio
import nimJPEGio/[quant, tables, types]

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
  let opts = JpegEncodeOptions()
  doAssert opts.layout == jlRgb and opts.stride == 0 and opts.quality == 75 and
    opts.colour == jcDefault and opts.subsampling == jss420 and
    opts.huffman == jhOptimised and opts.restartInterval == 0 and not opts.sharedTables and
    opts.inverted == jiAuto, "writer option defaults"
  doAssert high(JpegStatus) == jsBadSize and ord(jsBadSize) == ord(jsBadColour) + 1 and
    describe(jsBadSize) == "the width, height or row stride is not valid", "size status"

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
