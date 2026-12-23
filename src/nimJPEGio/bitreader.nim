## `bitreader` reads entropy-coded bits, Huffman symbols, and restart markers. Imports `types`.

import std/endians
import ./types

{.push raises: [].}

type BitReader* = object
  ## `bits` holds `cnt` bits; refill before using more, and keep `pos` in the input.
  ## `fake` of them are zeros added after the end of the data: once `cnt < fake`, some
  ## of those were used, and what was decoded from them does not count.
  bits*: uint64
  cnt*, fake*, pos*: int
  stop: bool
  ended*: bool
  code*: int ## the marker that stopped the reader

# The bit reader runs without the compiler's overflow and bounds checks.
# `refill` leaves at least 57 bits; a symbol takes at most 16 and a value at
# most 15 of them; every table index is masked or tested (`idx < nvals`).
# `-d:jpegChecked` builds it with the checks on.
when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

proc refill*(r: var BitReader, data: openArray[byte]) =
  ## Adds whole bytes until at least 57 bits are held. Fast part: when the next 8 bytes
  ## hold no 0xFF (no marker, no stuffed zero), up to 7 of them are taken at once (they
  ## are the bytes the loop below would take one at a time; it only runs on a partial
  ## fill, or near a 0xFF or the end of the data).
  if not r.stop and r.cnt <= 56 and r.pos + 8 <= data.len:
    var w: uint64
    copyMem(addr w, addr data[r.pos], 8)
    bigEndian64(addr w, addr w)
    if (((not w) - 0x0101010101010101'u64) and w and 0x8080808080808080'u64) == 0:
      let n = min((64 - r.cnt) shr 3, 7)
      r.bits = (r.bits shl (8 * n)) or (w shr (64 - 8 * n))
      r.cnt += 8 * n
      r.pos += n
  while r.cnt <= 56:
    var b = 0
    if not r.stop:
      if r.pos >= data.len:
        r.stop = true
        r.ended = true
      else:
        let x = int(data[r.pos])
        if x != 0xFF:
          b = x
          inc r.pos
        else:
          var p = r.pos + 1
          while p < data.len and data[p] == 0xFF:
            inc p
          if p >= data.len:
            r.stop = true
            r.ended = true
            r.pos = data.len
          elif data[p] == 0:
            b = 0xFF
            r.pos = p + 1
          else:
            r.stop = true
            r.code = int(data[p])
            r.pos = p - 1
    if r.stop:
      r.fake += 8
    r.bits = (r.bits shl 8) or uint64(b)
    r.cnt += 8

proc decodeHuff*(r: var BitReader, h: Huff, data: openArray[byte]): int {.inline.} =
  ## The next symbol, -1 for a bit pattern no code has.
  if r.cnt < 32:
    refill(r, data)
  let look = int((r.bits shr (r.cnt - FastBits)) and ((1'u64 shl FastBits) - 1))
  let e = int(h.fast[look])
  if e != 0:
    r.cnt -= e shr 8
    result = e and 255
  else:
    result = -1
    var l = FastBits + 1
    while l <= 16:
      let code = int((r.bits shr (r.cnt - l)) and ((1'u64 shl l) - 1))
      if code <= int(h.maxcode[l]):
        let idx = int(h.valptr[l]) + code - int(h.mincode[l])
        if idx >= 0 and idx < h.nvals:
          r.cnt -= l
          result = int(h.vals[idx])
        l = 17
      else:
        inc l

proc receiveExtend*(r: var BitReader, n: int): int {.inline.} =
  ## `n` (1..15) bits as a signed value, T.81 F.2.2.1 (`n` is 0 for no bits).
  if n == 0:
    result = 0
  else:
    let v = int((r.bits shr (r.cnt - n)) and ((1'u64 shl n) - 1))
    r.cnt -= n
    result =
      if v < (1 shl (n - 1)):
        v - (1 shl n) + 1
      else:
        v

proc getBit*(r: var BitReader, data: openArray[byte]): int {.inline.} =
  ## The next bit (zero bits past the end of the data, counted in `fake`).
  if r.cnt < 1:
    refill(r, data)
  r.cnt -= 1
  result = int((r.bits shr r.cnt) and 1)

proc getBits*(r: var BitReader, n: int): int {.inline.} =
  ## `n` (0..15) bits as an unsigned value; the caller has made sure they are there.
  if n == 0:
    result = 0
  else:
    result = int((r.bits shr (r.cnt - n)) and ((1'u64 shl n) - 1))
    r.cnt -= n

when not defined(jpegChecked):
  {.pop.}

type RestartStep* = enum
  ## `rsOk`: the expected restart; `rsEnded`: end of data or EOI; `rsBad`: another marker.
  rsOk
  rsEnded
  rsBad

proc syncRestart*(r: var BitReader, data: openArray[byte], expect: int): RestartStep =
  ## Moves to the restart marker that must come next and past it.
  var p = r.pos
  var m = -1
  while p < data.len and m < 0:
    if data[p] == 0xFF:
      var q = p + 1
      while q < data.len and data[q] == 0xFF:
        inc q
      if q >= data.len:
        p = data.len
      elif data[q] == 0:
        p = q + 1
      else:
        m = int(data[q])
        p = q + 1
    else:
      inc p
  if m < 0 or m == 0xD9:
    result = rsEnded
  elif m == 0xD0 + expect:
    result = rsOk
    r = BitReader(pos: p)
  else:
    result = rsBad
