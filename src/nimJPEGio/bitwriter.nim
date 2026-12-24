## Entropy bit packing into a caller's byte sequence.

import std/[bitops, endians]

{.push raises: [].}

const BlockReserve* = 512 ## Writable bytes reserved for one block and its scan overhead.

type BitWriter* = object
  ## While writing, dst.len includes spare space and up to 31 bits wait in acc.
  ## Keep using the same destination until finish writes the tail and trims dst.
  used: int
  pending: uint32
  acc: uint64

func initBitWriter*(dst: openArray[byte]): BitWriter =
  ## Starts immediately after the destination's existing contents.
  BitWriter(used: dst.len)

proc reserve(w: BitWriter, dst: var seq[byte], extra: uint) {.inline.} =
  # The cursor fits in int and extra is at most BlockReserve plus six bytes.
  let needed = uint(w.used) + extra
  if uint(dst.len) < needed:
    doAssert needed <= uint(high(int)), "entropy buffer length exceeds int"
    # The seq's capacity already grows geometrically. Doubling the length would
    # zero as many bytes as the caller's buffer already holds, once a scan.
    dst.setLen(int(needed))

proc reserveBlock*(w: BitWriter, dst: var seq[byte]) {.inline.} =
  ## Makes space for one whole block and any whole bytes still in the accumulator.
  # BlockReserve already accounts for the partial byte and its stuffing.
  # A sequential block needs at most 27 + 63 * 26 bits, charging ZRL and EOB
  # to the zeros they cover. With seven partial bits, padding and stuffing
  # can take 418 bytes. The progressive scan also budgets for buffered EOB data.
  reserve(w, dst, uint(BlockReserve) + 2 * uint(w.pending shr 3))

proc writeStuffedBytes(
    w: var BitWriter,
    dst: var openArray[byte],
    word: uint32,
    count: range[1 .. 4],
    ff: uint32,
) =
  let needed = count + countSetBits(ff)
  var used = w.used
  doAssert uint(used) + uint(needed) <= uint(dst.len), "entropy buffer is short"
  # The cursor starts at the prefix length. Each output byte, including any
  # stuffed zero, is covered by the room check before the first store.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  for shift in countdown((count - 1) * 8, 0, 8):
    let b = byte(word shr shift)
    dst[used] = b
    inc used
    if b == 0xFF:
      dst[used] = 0
      inc used
  when not defined(jpegChecked):
    {.pop.}
  w.used = used

proc writeBytes(
    w: var BitWriter, dst: var openArray[byte], word: uint32, count: range[1 .. 4]
) {.inline.} =
  # Adding one to the low seven bits sets bit 7 exactly when they were all ones.
  # AND with the original high bits to mark FF bytes. Unused high bytes are zero.
  let ff = ((word and 0x7F7F7F7F'u32) + 0x01010101'u32) and word and 0x80808080'u32
  if count == 4 and ff == 0:
    let used = w.used
    doAssert uint(used) + 4 <= uint(dst.len), "entropy buffer is short"
    # The cursor is nonnegative and the room check covers the whole word.
    when not defined(jpegChecked):
      {.push boundChecks: off, overflowChecks: off.}
    bigEndian32(addr dst[used], addr word)
    w.used = used + 4
    when not defined(jpegChecked):
      {.pop.}
  else:
    w.writeStuffedBytes(dst, word, count, ff)

proc putBits*(
    w: var BitWriter, dst: var openArray[byte], bits: uint32, n: range[0 .. 27]
) {.inline.} =
  ## Buffers the low n bits, most significant first, and writes each full 32-bit
  ## group. Reserve space for the coded bytes and any stuffing before calling.
  # Up to 31 pending bits plus 27 new ones fit in the accumulator, with at most
  # one group of four bytes ready to write. Only the low pending bits are live.
  w.acc = (w.acc shl n) or (uint64(bits) and ((1'u64 shl n) - 1))
  w.pending += uint32(n)
  if w.pending >= 32:
    w.pending -= 32
    w.writeBytes(dst, uint32(w.acc shr w.pending), 4)

proc flushBits(w: var BitWriter, dst: var openArray[byte]) =
  if w.pending != 0:
    let pad = (32'u32 - w.pending) and 7
    let bits = w.acc and ((1'u64 shl w.pending) - 1)
    let word = uint32((bits shl pad) or ((1'u64 shl pad) - 1))
    w.writeBytes(dst, word, int((w.pending + pad) shr 3))
    w.pending = 0

proc writeRestart*(w: var BitWriter, dst: var seq[byte], index: int) =
  ## Pads the entropy segment and writes the raw RST marker, cycling every eight.
  reserve(w, dst, 2 + 2 * uint((w.pending + 7) shr 3))
  w.flushBits(dst)
  dst[w.used] = 0xFF
  dst[w.used + 1] = byte(0xD0 + (index and 7))
  w.used += 2

proc finish*(w: var BitWriter, dst: var seq[byte]) =
  ## Pads with one-bits and trims the destination to the bytes written.
  w.flushBits(dst)
  dst.setLen(w.used)
