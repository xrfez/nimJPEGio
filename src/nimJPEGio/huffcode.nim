## Canonical Huffman codes for JPEG entropy writing.

import std/heapqueue

{.push raises: [].}

type
  HuffSpec* = object
    ## DHT counts and symbols in increasing code length, then code order.
    counts*: array[1 .. 16, byte]
    values*: array[256, byte] ## Only the first sum(counts) entries are used.

  HuffCode* = object
    ## Right-aligned code bits. A length of zero denotes an absent symbol.
    bits*: uint16
    length*: uint8

  HuffCodes* = object ## Huffman codes indexed by symbol.
    entries: array[byte, HuffCode]

func `[]`*(codes: HuffCodes, symbol: byte): HuffCode {.inline.} =
  ## Returns the code or a zero-length entry when the symbol is absent.
  codes.entries[symbol]

func buildCodes*(spec: HuffSpec, codes: var HuffCodes): bool =
  ## Builds canonical codes, leaving codes unchanged on an invalid specification.
  var
    table: HuffCodes
    code, pos: int
  for length, count in spec.counts:
    let n = int(count)
    # T.81 C.2 reserves the all-ones code so one-bit padding is unambiguous.
    if code + n >= 1 shl length or n > spec.values.len - pos:
      return false
    for i in 0 ..< n:
      let symbol = spec.values[pos + i]
      if table[symbol].length != 0:
        return false
      table.entries[symbol] = HuffCode(bits: uint16(code + i), length: uint8(length))
    pos += n
    code = (code + n) shl 1
  codes = table
  result = true

const
  Reserved = 256
  MaxWeight = high(int64) div 512 # 256 of these plus the reserved one fit in int64

type
  # Heap order is by weight, then by decreasing symbol.
  Subtree = tuple[weight: int64, negSymbol, node: int]
  Lengths = array[257, int]

func codeLengths(freq: array[257, int64]): Lengths =
  var trees: HeapQueue[Subtree]
  for symbol in 0 ..< Reserved:
    if freq[symbol] > 0:
      trees.push((min(freq[symbol], MaxWeight), -symbol, symbol))
  trees.push((1'i64, -Reserved, Reserved))

  # Number parents after their children. The first minimum represents the
  # merged tree in subsequent ties (T.81 Figure K.2).
  var
    children: array[257 .. 512, tuple[left, right: int]]
    root = Reserved
  while trees.len > 1:
    let
      a = trees.pop()
      b = trees.pop()
    inc root
    children[root] = (a.node, b.node)
    trees.push((a.weight + b.weight, a.negSymbol, root))

  # Walk the merges backwards so even a depth of 256 needs no recursion.
  var depth: array[513, int]
  for node in countdown(root, 257):
    let (left, right) = children[node]
    depth[left] = depth[node] + 1
    depth[right] = depth[node] + 1
  for symbol in 0 .. Reserved:
    result[symbol] = depth[symbol]

func shorten(counts: var array[257, int]) =
  # Figure K.3 replaces two deepest siblings by their parent and splits
  # a shallower leaf to keep both the leaf count and the prefix space.
  for length in countdown(256, 17):
    while counts[length] > 0:
      var donor = length - 2
      while counts[donor] == 0:
        dec donor
      counts[length] -= 2
      inc counts[length - 1]
      dec counts[donor]
      counts[donor + 1] += 2

func optimalSpec*(freq: array[257, int64]): HuffSpec =
  ## Builds a T.81 K.2 table for the positive counts in slots 0..255.
  ## Counts above high(int64) div 512 are taken as that value.
  ## Slot 256 always has weight one. Returns an empty table if no symbol occurs.
  let lengths = codeLengths(freq)
  var counts: array[257, int]
  for length in lengths:
    inc counts[length]

  # K.3 changes the boundaries between lengths, preserving the original
  # order by depth and then by symbol.
  result = HuffSpec()
  var pos = 0
  for length in 1 .. max(lengths):
    for symbol in 0 ..< Reserved:
      if lengths[symbol] == length:
        result.values[pos] = byte(symbol)
        inc pos

  shorten(counts)
  # Remove the all-ones code. With only the reserved leaf its depth is zero.
  var longest = 16
  while counts[longest] == 0:
    dec longest
  dec counts[longest]
  for length in 1 .. 16:
    result.counts[length] = byte(counts[length])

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
