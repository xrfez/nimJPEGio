## Canonical Huffman codes for JPEG entropy writing.

import std/heapqueue
import ./tables

export HuffSpec, AnnexKLumaDc, AnnexKChromaDc, AnnexKLumaAc, AnnexKChromaAc

{.push raises: [].}

type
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
