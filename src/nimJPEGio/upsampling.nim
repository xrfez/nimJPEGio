## `upsampling` scales component planes to full-width rows. Imports `decoderstate`.

from std/bitops import fastLog2
import ./decoderstate

{.push raises: [].}

const
  KindCopy* = 0 ## the component is at full size
  KindH2V1* = 1 ## triangle filter, 2:1 across
  KindH2V2* = 2 ## triangle filter, 2:1 across and down
  KindH1V2* = 3 ## triangle filter, 2:1 down
  KindRepeat* = 4 ## replication through a map

# The middle of the triangle filters, as kernels over `openArray` rows (see the interleavers
# in output.nim: a loop that indexes the decoder's `seq` rows stays scalar). 16-bit arithmetic
# (the sums are at most 4088) gives 16 lanes of a 256-bit vector. The ends of a row are
# the callers'.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc h2v1Mid(s: openArray[byte], dst: var openArray[byte], cw: int) =
  ## Output samples 2 to `2 * cw - 3` of a row of `cw` samples (`cw >= 3`).
  for x in 1 ..< cw - 1:
    let cur = 3'u16 * uint16(s[x])
    dst[2 * x] = byte((cur + uint16(s[x - 1]) + 1) shr 2)
    dst[2 * x + 1] = byte((cur + uint16(s[x + 1]) + 2) shr 2)

proc h2v2Mid(s0, s1: openArray[byte], dst: var openArray[byte], cw: int) =
  ## The same for the filter over two rows, `s0` the near one, weights 3 and 1.
  for x in 1 ..< cw - 1:
    let last = 3'u16 * uint16(s0[x - 1]) + uint16(s1[x - 1])
    let cur = 3'u16 * uint16(s0[x]) + uint16(s1[x])
    let nxt = 3'u16 * uint16(s0[x + 1]) + uint16(s1[x + 1])
    dst[2 * x] = byte((3'u16 * cur + last + 8) shr 4)
    dst[2 * x + 1] = byte((3'u16 * cur + nxt + 7) shr 4)

proc h1v2Row(s0, s1: openArray[byte], dst: var openArray[byte], w: int, bias: uint16) =
  for x in 0 ..< w:
    dst[x] = byte((3'u16 * uint16(s0[x]) + uint16(s1[x]) + bias) shr 2)

proc copyRow(s: openArray[byte], dst: var openArray[byte]) =
  ## `s` into the start of `dst`. The caller has proven `s.len <= dst.len`.
  for x in 0 ..< s.len:
    dst[x] = s[x]

when not defined(jpegChecked):
  {.pop.}

proc upsampleRow*(
    c: Comp,
    plane: openArray[byte],
    xmap: openArray[int32],
    mcuH, w, y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## Row `y` at output width into `dst` (at least `w + c.side` long).
  ## `mcuH` is the height of a whole MCU in output pixels. Returns
  ## false when nothing was written (the caller then clears the row).
  ## Everything the loops index is tested here first, in a way that cannot overflow;
  ## all but the loop over `xmap` then run without the compiler's checks. The triangle
  ## kinds are for components at least 3 samples wide (the caller chooses), as in libjpeg.
  let st = c.stride
  let cw = c.cw
  if st < 1 or c.rows < 1 or c.rows > plane.len div st or c.side < 1 or
      w > dst.len - c.side or y < 0 or cw < 1 or c.ch < 1 or cw > st or c.ch > c.rows or
      w < 1:
    return false
  case kind
  of KindCopy:
    if y < c.rows and w <= st:
      result = true
      let o = y * st
      # Tested above: o + w <= (y + 1) * st <= c.rows * st <= plane.len, and w < dst.len.
      copyRow(plane.toOpenArray(o, o + w - 1), dst)
  of KindH2V1:
    if cw >= 3 and 2 * cw <= dst.len:
      result = true
      let o = min(y, c.ch - 1) * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      dst[0] = plane[o]
      dst[1] = byte((3 * int(plane[o]) + int(plane[o + 1]) + 2) shr 2)
      h2v1Mid(plane.toOpenArray(o, o + cw - 1), dst, cw)
      let e = cw - 1
      dst[2 * e] = byte((3 * int(plane[o + e]) + int(plane[o + e - 1]) + 1) shr 2)
      dst[2 * e + 1] = plane[o + e]
      when not defined(jpegChecked):
        {.pop.}
  of KindH2V2:
    if cw >= 3 and 2 * cw <= dst.len:
      result = true
      let sy = min(y shr 1, c.ch - 1)
      let ny =
        if (y and 1) == 0:
          max(sy - 1, 0)
        else:
          min(sy + 1, c.ch - 1)
      let o0 = sy * st
      let o1 = ny * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      let cur = 3 * int(plane[o0]) + int(plane[o1])
      let nxt = 3 * int(plane[o0 + 1]) + int(plane[o1 + 1])
      dst[0] = byte((4 * cur + 8) shr 4)
      dst[1] = byte((3 * cur + nxt + 7) shr 4)
      h2v2Mid(
        plane.toOpenArray(o0, o0 + cw - 1), plane.toOpenArray(o1, o1 + cw - 1), dst, cw
      )
      let e = cw - 1
      let pe = 3 * int(plane[o0 + e]) + int(plane[o1 + e])
      let pp = 3 * int(plane[o0 + e - 1]) + int(plane[o1 + e - 1])
      dst[2 * e] = byte((3 * pe + pp + 8) shr 4)
      dst[2 * e + 1] = byte((4 * pe + 7) shr 4)
      when not defined(jpegChecked):
        {.pop.}
  of KindH1V2:
    if w <= st:
      result = true
      let sy = min(y shr 1, c.ch - 1)
      let ny =
        if (y and 1) == 0:
          max(sy - 1, 0)
        else:
          min(sy + 1, c.ch - 1)
      let bias = if (y and 1) == 0: 1 else: 2
      let o0 = sy * st
      let o1 = ny * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      h1v2Row(
        plane.toOpenArray(o0, o0 + w - 1),
        plane.toOpenArray(o1, o1 + w - 1),
        dst,
        w,
        uint16(bias),
      )
      when not defined(jpegChecked):
        {.pop.}
  else:
    let sy = min((y * c.v * c.side) div mcuH, c.ch - 1)
    if xmap.len >= w:
      result = true
      let o = sy * st
      for x in 0 ..< w:
        let sx = int(xmap[x])
        if sx >= 0 and sx < st:
          dst[x] = plane[o + sx]

proc upsampleGuarded*(
    c: Comp,
    plane: openArray[byte],
    done: openArray[bool],
    y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## The triangle kinds for a picture with MCUs that did not decode: a
  ## neighbouring sample that lies in a block that was not decoded is replaced
  ## by the sample itself, as at the edge of the picture, so the garbage of an
  ## empty plane never reaches a good MCU. Plain checked code: damaged pictures
  ## are rare.
  let st = c.stride
  if st < 1 or c.rows < 1 or int64(st) * int64(c.rows) > int64(plane.len) or
      dst.len < (if kind == KindH1V2: c.cw else: 2 * c.cw) or y < 0 or c.cw < 1 or
      c.ch < 1 or c.cw > st or c.ch > c.rows or done.len < c.gridW * c.gridH:
    return false
  result = true
  # The transform side is a power of two. Compute the shift once per row.
  let shift = fastLog2(c.side)
  template ok(x, yy: int): bool =
    x >= 0 and x < c.cw and yy >= 0 and yy < c.ch and
      done[(yy shr shift) * c.gridW + (x shr shift)]

  template at(x, yy: int): int =
    int(plane[yy * st + x])

  case kind
  of KindH2V1:
    let sy = min(y, c.ch - 1)
    for x in 0 ..< c.cw:
      let cur = at(x, sy)
      let prev =
        if ok(x - 1, sy):
          at(x - 1, sy)
        else:
          cur
      let nxt =
        if ok(x + 1, sy):
          at(x + 1, sy)
        else:
          cur
      dst[2 * x] = byte((3 * cur + prev + 1) shr 2)
      dst[2 * x + 1] = byte((3 * cur + nxt + 2) shr 2)
  of KindH2V2:
    let sy = min(y shr 1, c.ch - 1)
    let ny =
      if (y and 1) == 0:
        max(sy - 1, 0)
      else:
        min(sy + 1, c.ch - 1)
    template colsum(x: int): int =
      3 * at(x, sy) + (if ok(x, ny): at(x, ny) else: at(x, sy))

    for x in 0 ..< c.cw:
      let cur = colsum(x)
      let last =
        if ok(x - 1, sy):
          colsum(x - 1)
        else:
          cur
      let nxt =
        if ok(x + 1, sy):
          colsum(x + 1)
        else:
          cur
      dst[2 * x] = byte((3 * cur + last + 8) shr 4)
      dst[2 * x + 1] = byte((3 * cur + nxt + 7) shr 4)
  else:
    let sy = min(y shr 1, c.ch - 1)
    let ny =
      if (y and 1) == 0:
        max(sy - 1, 0)
      else:
        min(sy + 1, c.ch - 1)
    let bias = if (y and 1) == 0: 1 else: 2
    for x in 0 ..< min(c.cw, dst.len):
      let a = at(x, sy)
      let b =
        if ok(x, ny):
          at(x, ny)
        else:
          a
      dst[x] = byte((3 * a + b + bias) shr 2)
