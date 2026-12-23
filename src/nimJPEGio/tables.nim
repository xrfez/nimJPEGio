## `tables` builds Huffman tables and reads quantisation tables. Imports `types`.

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
      p += 64 * (pq + 1)
