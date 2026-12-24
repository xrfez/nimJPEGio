## Entropy bit packing into a caller's byte sequence.

{.push raises: [].}

const BlockReserve* = 512 ## Writable bytes reserved before each block.

type BitWriter* = object
  ## While writing, dst.len includes spare space. Keep using the same destination
  ## until finish trims it to the actual number of bytes written.
  used, pending: int
  acc: uint64

func initBitWriter*(dst: openArray[byte]): BitWriter =
  ## Starts immediately after the destination's existing contents.
  BitWriter(used: dst.len)

proc reserve(w: BitWriter, dst: var seq[byte], extra: int) =
  if dst.len - w.used < extra:
    # uint, so adding a native int length cannot overflow before the check.
    let needed = uint(w.used) + uint(extra)
    doAssert needed <= uint(high(int)), "entropy buffer length exceeds int"
    # The seq's capacity already grows geometrically. Doubling the length would
    # zero as many bytes as the caller's buffer already holds, once a scan.
    dst.setLen(int(needed))

proc reserveBlock*(w: BitWriter, dst: var seq[byte]) {.inline.} =
  ## Makes space for one whole block before writing any of its bits.
  reserve(w, dst, BlockReserve)

# In a sequential block, the first symbol takes at most 16 + 11 bits. Each of the 63 AC positions
# costs at most 16 + 10 bits, charging ZRL and EOB to the zeros they cover.
# Including 7 bits carried in, a block can occupy at most ceil(1672/8) = 209
# bytes even if padded at its end. Stuffing can double that to at most 418
# bytes, below the 512 bytes reserved. Each call adds at most 27 bits to
# the 7 pending bits, so the unread bits fit in the uint64 accumulator.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc putBits*(
    w: var BitWriter, dst: var openArray[byte], bits: uint32, n: range[0 .. 27]
) =
  ## Appends the low n bits, most significant first. Needs reserved space.
  w.acc = (w.acc shl n) or (uint64(bits) and ((1'u64 shl n) - 1))
  w.pending += n
  while w.pending >= 8:
    w.pending -= 8
    let b = byte((w.acc shr w.pending) and 255)
    dst[w.used] = b
    inc w.used
    if b == 0xFF:
      dst[w.used] = 0
      inc w.used

when not defined(jpegChecked):
  {.pop.}

proc pad(w: var BitWriter, dst: var openArray[byte]) =
  if w.pending != 0:
    w.putBits(dst, 0x7F, 8 - w.pending)

proc writeRestart*(w: var BitWriter, dst: var seq[byte], index: int) =
  ## Pads the entropy segment and writes the raw RST marker, cycling every eight.
  reserve(w, dst, 4)
  w.pad(dst)
  dst[w.used] = 0xFF
  dst[w.used + 1] = byte(0xD0 + (index and 7))
  w.used += 2

proc finish*(w: var BitWriter, dst: var seq[byte]) =
  ## Pads with one-bits and trims the destination to the bytes written.
  w.pad(dst)
  dst.setLen(w.used)
