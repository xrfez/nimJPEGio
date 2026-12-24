## Shared Annex K Huffman specifications and table parsing. Imports `types`.

import std/importutils
import ./types

{.push raises: [].}

privateAccess(JpegTables)

func be16*(data: openArray[byte], p: int): int {.inline.} =
  ## Needs `0 <= p <= data.len - 2`. Reads those two bytes as a big-endian integer.
  (int(data[p]) shl 8) or int(data[p + 1])

const Zigzag* = [
  0'u8, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41,
  34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30,
  37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
] ## Index only with `k` in 0..63. Zigzag order to natural order.

type HuffSpec* = object
  ## DHT counts and symbols in increasing code length, then code order.
  counts*: array[1 .. 16, byte]
  values*: array[256, byte] ## Only the first sum(counts) entries are used.

func annexSpec(counts: array[1 .. 16, byte], values: openArray[byte]): HuffSpec =
  result = HuffSpec(counts: counts)
  for i, symbol in values:
    result.values[i] = symbol

const
  AnnexKLumaDc* = annexSpec(
    [0'u8, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0],
    [0'u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
  ) ## T.81 Table K.3.
  AnnexKChromaDc* = annexSpec(
    [0'u8, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0],
    [0'u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
  ) ## T.81 Table K.4.
  AnnexKLumaAc* = annexSpec(
    [0'u8, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125],
    [
      0x01'u8, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13,
      0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42,
      0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A,
      0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x34, 0x35,
      0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A,
      0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67,
      0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84,
      0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
      0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3,
      0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7,
      0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1,
      0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4,
      0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA,
    ],
  ) ## T.81 Table K.5.
  AnnexKChromaAc* = annexSpec(
    [0'u8, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119],
    [
      0x00'u8, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51,
      0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1,
      0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0, 0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24,
      0x34, 0xE1, 0x25, 0xF1, 0x17, 0x18, 0x19, 0x1A, 0x26, 0x27, 0x28, 0x29, 0x2A,
      0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
      0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66,
      0x67, 0x68, 0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x82,
      0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96,
      0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA,
      0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
      0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9,
      0xDA, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF2, 0xF3, 0xF4,
      0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA,
    ],
  ) ## T.81 Table K.6.

proc buildHuff(h: var Huff, counts: array[16, int], vals: openArray[byte]): bool =
  ## Canonical codes from the lengths; false when over-subscribed or when a
  ## length takes the all-ones code (T.81 C.2 reserves it).
  h = Huff()
  var code = 0
  var k = 0
  for l in 1 .. 16:
    let n = counts[l - 1]
    h.valptr[l] = int32(k)
    h.mincode[l] = int32(code)
    if n > 0:
      if code + n >= (1 shl l) or k + n > vals.len:
        return false
      h.maxcode[l] = int32(code + n - 1)
      if l <= FastBits:
        for i in 0 ..< n:
          let first = (code + i) shl (FastBits - l)
          let e = uint16((l shl 8) or int(vals[k + i]))
          for j in 0 ..< (1 shl (FastBits - l)):
            h.fast[first + j] = e
          let sym = int(vals[k + i])
          let sz = sym and 15
          if sz > 0 and l + sz <= FastBits:
            for j in 0 ..< (1 shl (FastBits - l)):
              let mag = (j shr (FastBits - l - sz)) and ((1 shl sz) - 1)
              let v =
                if mag < (1 shl (sz - 1)):
                  mag - (1 shl sz) + 1
                else:
                  mag
              h.fastAc[first + j] = int32((v shl 8) or ((sym shr 4) shl 4) or (l + sz))
    else:
      h.maxcode[l] = -1
    k += n
    code = (code + n) shl 1
  for i in 0 ..< k:
    h.vals[i] = vals[i]
  h.nvals = k
  h.valid = true
  result = true

proc decodedHuff(spec: HuffSpec): Huff =
  var counts: array[16, int]
  for length, count in spec.counts:
    counts[length - 1] = int(count)
  doAssert buildHuff(result, counts, spec.values)

proc huffmanSpec*(h: Huff, spec: var HuffSpec): bool =
  ## Recovers the canonical DHT definition when it agrees with the decoder's tables.
  var
    counts: array[16, int]
    total = 0
  for length in 1 .. 16:
    if h.maxcode[length] != -1:
      let count = int64(h.maxcode[length]) - int64(h.mincode[length]) + 1
      if count < 1 or count > min(255, h.vals.len - total):
        return false
      counts[length - 1] = int(count)
      total += int(count)
  var canonical: Huff
  if buildHuff(canonical, counts, h.vals.toOpenArray(0, total - 1)) and canonical == h:
    spec.values = h.vals
    for i, count in counts:
      spec.counts[i + 1] = byte(count)
    result = true

const
  StandardDc = [decodedHuff(AnnexKLumaDc), decodedHuff(AnnexKChromaDc)]
  StandardAc = [decodedHuff(AnnexKLumaAc), decodedHuff(AnnexKChromaAc)]

proc useStandardHuff(h: var Huff, slot: int, standard: array[2, Huff]): bool =
  if not h.valid and slot < standard.len:
    h = standard[slot]
  result = h.valid

proc resolveSequentialHuff*(tabs: var JpegTables, dc, ac: int): bool =
  ## Resolves DC and AC slots in 0..3 for a sequential scan. Fills undefined
  ## slots 0 and 1 from Annex K. Returns whether both slots are now defined.
  useStandardHuff(tabs.dc[dc], dc, StandardDc) and
    useStandardHuff(tabs.ac[ac], ac, StandardAc)

proc parseDht*(tabs: var JpegTables, data: openArray[byte], a, b: int): JpegStatus =
  ## `a..<b` is the segment body, `0 <= a <= b <= data.len`. Reads DHT tables into `tabs`.
  var p = a
  result = jsOk
  while p < b and result == jsOk:
    if p + 17 > b:
      result = jsBadTable
    else:
      let tc = int(data[p]) shr 4
      let th = int(data[p]) and 15
      var counts: array[16, int]
      var total = 0
      for i in 0 ..< 16:
        counts[i] = int(data[p + 1 + i])
        total += counts[i]
      p += 17
      if tc > 1 or th > 3 or total > 256 or p + total > b:
        result = jsBadTable
      else:
        var okTable = false
        if tc == 0:
          okTable = buildHuff(tabs.dc[th], counts, data.toOpenArray(p, p + total - 1))
        else:
          okTable = buildHuff(tabs.ac[th], counts, data.toOpenArray(p, p + total - 1))
        if not okTable:
          result = jsBadTable
        p += total

proc parseDqt*(tabs: var JpegTables, data: openArray[byte], a, b: int): JpegStatus =
  ## `a..<b` is the segment body, `0 <= a <= b <= data.len`. Reads quantisation
  ## tables into `tabs`.
  var p = a
  result = jsOk
  while p < b and result == jsOk:
    let pq = int(data[p]) shr 4
    let tq = int(data[p]) and 15
    inc p
    if pq > 1 or tq > 3 or p + 64 * (pq + 1) > b:
      result = jsBadTable
    else:
      for k in 0 ..< 64:
        if pq == 0:
          tabs.quant[tq][k] = uint16(data[p + k])
        else:
          tabs.quant[tq][k] = uint16(be16(data, p + 2 * k))
      tabs.hasQuant[tq] = true
      tabs.wideQuant[tq] = pq != 0
      p += 64 * (pq + 1)
