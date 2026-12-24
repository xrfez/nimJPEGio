## Returned an empty table, inserted an unused symbol, reversed ties and changed
## the representative of a merge. Removed the count cap, skipped merges, bypassed
## the depth filter, K.3 and its donor search, and kept the reserved code.
## Stopped shortening at depth 60. Swapped the first and last symbols and
## reversed the order in larger tables.

import std/[algorithm, assertions, random]
import nimJPEGio/huffcode

type Frequencies = array[257, int64]

proc checkTable(freq: Frequencies, spec: HuffSpec): HuffCodes =
  doAssert optimalSpec(freq) == spec, "same counts gave different tables"
  doAssert buildCodes(spec, result), "invalid Huffman specification"
  # A code occupies one interval of the 16-bit space, including all its extensions.
  var pos, past, longest: int
  for length, count in spec.counts:
    for i in 0 ..< int(count):
      let code = result[spec.values[pos]]
      doAssert int(code.length) == length and length <= 16, "wrong code length"
      let first = int(code.bits) shl (16 - length)
      doAssert first >= past, "overlapping prefixes"
      past = first + (1 shl (16 - length))
      doAssert past < 65536, "all-ones code"
      longest = length
      inc pos
  doAssert past + (1 shl (16 - longest)) == 65536, "wrong reserved length"
  for symbol in 0 .. 255:
    doAssert (result[byte(symbol)].length > 0) == (freq[symbol] > 0), "wrong symbol set"

proc expect(freq: Frequencies, counts, values: openArray[byte], label: string) =
  var expected: HuffSpec
  for i, n in counts:
    expected.counts[i + 1] = n
  for i, symbol in values:
    expected.values[i] = symbol
  let spec = optimalSpec(freq)
  doAssert spec.counts == expected.counts, label & " length counts"
  doAssert spec.values == expected.values, label & " symbol order"
  discard checkTable(freq, spec)

block equalWeights:
  # Four ones plus R. Merge (R,3) and (2,1), then (0,R) since R wins
  # the tie at weight two. The root joins 2 and 0. Only 3 and R reach depth 3.
  var freq: Frequencies
  for i in 0 .. 3:
    freq[i] = 1
  expect(freq, [0'u8, 3, 1], [0'u8, 1, 2, 3], "equal weights")

block mergedTies:
  # Weights 1,1,2,4 plus R. (R,1) weighs 2 and retains R, so (0,R)
  # weighs 3. Join (2,0) and finally (3,2). The depths are 3,4,2,1,4.
  var freq: Frequencies
  freq[0] = 1
  freq[1] = 1
  freq[2] = 2
  freq[3] = 4
  freq[256] = high(int64)
  expect(freq, [1'u8, 1, 1, 1], [3'u8, 2, 0, 1], "merged ties")

block fibonacci:
  # Starting at 1,2 gives one leaf at each depth 1..29 and two at 30.
  # K.3 leaves sixteen at depth 16 before removing R.
  var freq: Frequencies
  freq[0] = 1
  freq[1] = 2
  for i in 2 ..< 30:
    freq[i] = freq[i - 1] + freq[i - 2]
  expect(
    freq,
    [1'u8, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 2, 15],
    [
      29'u8, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17, 16, 15, 14, 13, 12, 11, 10,
      9, 8, 7, 6, 5, 4, 3, 2, 1, 0,
    ],
    "Fibonacci",
  )

  # A chain deeper than 60 still has to preserve every symbol after shortening.
  for i in 30 ..< 75:
    freq[i] = freq[i - 1] + freq[i - 2]
  discard checkTable(freq, optimalSpec(freq))

block cappedCounts:
  var freq: Frequencies
  for i in 0 .. 3:
    freq[i] = high(int64) div 512
  let capped = optimalSpec(freq)
  freq[3] = high(int64)
  doAssert optimalSpec(freq) == capped, "oversized count changed the table"

block boundaries:
  var freq: Frequencies
  expect(freq, [], [], "empty")
  freq[255] = high(int64)
  expect(freq, [1'u8], [255'u8], "single symbol")
  var symbols: array[256, byte]
  for weight in [1'i64, high(int64) div 512, high(int64)]:
    for i in 0 .. 255:
      freq[i] = weight
      symbols[i] = byte(i)
    expect(freq, [0'u8, 0, 0, 0, 0, 0, 0, 255, 1], symbols, "full alphabet")

func minimumBits(weights: openArray[int64], first, slots, depth: int): int64 =
  # Enumerate full binary tree shapes by choosing the leaves at each level.
  # Assign the heaviest remaining weights to the shallowest available slots.
  let remaining = weights.len - first
  if slots == remaining:
    result = 0
    for i in first ..< weights.len:
      result += weights[i] * depth
  else:
    result = high(int64)
    var cost = 0'i64
    for leaves in 0 ..< slots:
      let children = 2 * (slots - leaves)
      if children <= remaining - leaves:
        result =
          min(result, cost + minimumBits(weights, first + leaves, children, depth + 1))
      cost += weights[first + leaves] * depth

func bitCost(freq: Frequencies, codes: HuffCodes): int64 =
  result = 0
  for i in 0 .. 255:
    if freq[i] > 0:
      let length = codes[byte(i)].length
      if length == 0:
        return high(int64)
      result += freq[i] * int64(length)

proc checkCosts(freq: Frequencies, codes: HuffCodes, annex: openArray[HuffCodes]) =
  let cost = bitCost(freq, codes)
  for table in annex:
    doAssert cost <= bitCost(freq, table), "more bits than Annex K"
  var weights = @[1'i64]
  var longest = 0
  for i in 0 .. 255:
    if freq[i] > 0:
      weights.add freq[i]
      longest = max(longest, int(codes[byte(i)].length))
  if weights.len <= 9:
    # The reserved leaf has a sibling at the same depth, except in the empty tree.
    weights.sort(Descending)
    doAssert cost + longest == minimumBits(weights, 0, 1, 0), "nonminimal small tree"

proc randomCounts(rng: var Rand, shape: int): Frequencies =
  # Sample tiny, DC, AC and unrestricted alphabets. The largest possible
  # cost here is 256 * 16 * 2^47, so the comparisons fit in int64.
  result = default(Frequencies)
  var symbols: array[256, byte]
  for i in 0 .. 255:
    symbols[i] = byte(i)
  let n =
    case shape
    of 0:
      rng.rand(8)
    of 1:
      rng.rand(12)
    of 2, 3:
      rng.rand(162)
    of 4:
      256
    else:
      rng.rand(256)
  case shape
  of 1:
    rng.shuffle(symbols.toOpenArray(0, 11))
  of 2, 3:
    symbols = AnnexKLumaAc.values
    rng.shuffle(symbols.toOpenArray(0, 161))
  else:
    rng.shuffle(symbols)
  for i in 0 ..< n:
    result[symbols[i]] =
      case shape
      of 3, 5:
        1'i64 shl rng.rand(47)
      of 4, 6:
        int64(rng.rand(1 .. 4))
      else:
        int64(rng.rand(1 .. 1000000))

block randomTables:
  var annex: array[4, HuffCodes]
  for i, spec in [AnnexKLumaDc, AnnexKChromaDc, AnnexKLumaAc, AnnexKChromaAc]:
    doAssert buildCodes(spec, annex[i])
  var rng = initRand(74281)
  for i in 0 ..< 2000:
    let freq = randomCounts(rng, i mod 8)
    let codes = checkTable(freq, optimalSpec(freq))
    checkCosts(freq, codes, annex)
