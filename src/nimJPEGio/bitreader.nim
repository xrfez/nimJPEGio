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
  fault*: JpegStatus
    ## the first fault noted since the reader started, at the scan or a restart marker

# The bit reader runs without the compiler's overflow and bounds checks.
# `refill` leaves at least 57 bits; a symbol takes at most 16 of them, a bad code
# (`skipBadCode`) 17, and a value at most 15; every table index is masked or tested
# (`idx < nvals`).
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

func overrun*(r: BitReader): bool {.inline.} =
  ## Whether bits from behind the end of the data were used.
  r.cnt < r.fake

proc noteFault*(r: var BitReader) =
  ## Keeps what is wrong here as the reader's fault, unless it has one already.
  if r.fault == jsOk:
    r.fault = if r.overrun and (r.ended or r.code == 0xD9): jsTruncated else: jsDamaged

proc skipBadCode*(r: var BitReader): int =
  ## Passes over a bit pattern that no code has, as libjpeg does: it takes 17 bits, one
  ## more than the longest code, and counts as symbol 0, which is returned. The caller
  ## holds the 32 bits that `decodeHuff` had.
  noteFault(r)
  r.cnt -= 17
  result = 0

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

proc nextMarker(data: openArray[byte], pos: var int): int =
  ## The code of the next marker at or after `pos`, and `pos` moved past it, or -1 when
  ## the data ends first. A stuffed zero is no marker, and fill bytes belong to the one
  ## they precede.
  result = -1
  while pos < data.len and result < 0:
    if data[pos] == 0xFF:
      inc pos
      while pos < data.len and data[pos] == 0xFF:
        inc pos
      if pos < data.len:
        if data[pos] != 0:
          result = int(data[pos])
        inc pos
    else:
      inc pos

proc nextInterval*(
    r: var BitReader, data: openArray[byte], due, count: int, status: var JpegStatus
): int =
  ## Moves past the next restart marker and returns the interval that begins there. `due`
  ## is the one that must come next, whether the last one decoded or not. The scan is
  ## over when the result is `count`, its number of intervals, or more. The first fault
  ## of a scan stays in `status`. When the scan is over, the reader stays where it was.
  ##
  ## A marker says its interval modulo 8. By how far that number is ahead of `due`:
  ## * 0: `due` begins here;
  ## * 1, 2: so many intervals were lost, and the one it names begins here;
  ## * 6, 7: 2 or 1 behind, an earlier marker again: it is passed over;
  ## * 3, 4, 5: the number itself is damaged, and `due` begins here.
  ##
  ## So one damaged number puts one interval at most in the wrong place: the markers
  ## after it are then seen as earlier ones until the place is right again. Being three
  ## places off does not heal. libjpeg follows the same rule. Any other marker ends the
  ## scan.
  ##
  ## The time stays linear in the length of the data: the reader stops before a marker,
  ## the search starts there, and no marker is looked at again once it is passed. An
  ## interval without data costs one MCU, so damage adds at most one for each marker.
  var p = r.pos
  result = -1
  while result < 0:
    let m = nextMarker(data, p)
    var fault = jsDamaged
    if m >= 0xD0 and m <= 0xD7:
      let ahead = (m - 0xD0 + 1 - due) and 7
      case ahead
      of 0:
        fault = jsOk
        result = due
      of 1, 2:
        result = due + ahead
      of 6, 7:
        discard
      else:
        result = due
    else:
      result = count
      if m < 0 or m == 0xD9:
        fault = jsTruncated
    if status == jsOk:
      status = fault
  if result < count:
    r = BitReader(pos: p)
