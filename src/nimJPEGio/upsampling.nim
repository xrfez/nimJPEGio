## `upsampling` scales component planes to full-width rows. Imports
## `decoderstate` and `layout`.

from std/bitops import fastLog2
import ./[decoderstate, layout]

{.push raises: [].}

const
  KindCopy* = 0 ## the component is at full size
  KindH2V1* = 1 ## triangle filter, 2:1 across
  KindH2V2* = 2 ## triangle filter, 2:1 across and down
  KindH1V2* = 3 ## triangle filter, 2:1 down
  KindRepeat* = 4 ## replication through a map

# The rows, with the compiler's checks on. `sourceRows` picks rows of the picture and stops
# at the picture's edge. `rowStart` then finds them in the plane, which may hold only some
# of the picture's rows; `holds` says whether it does.

func fits(c: Comp, size: int): bool {.inline.} =
  ## Whether a plane of `size` samples has all the slots of the component, padding
  ## included. A quotient, because the product of a hostile geometry could overflow.
  c.side in 1 .. c.stride and c.resident.samples.count <= size div c.stride and
    c.cw in 1 .. c.stride and c.ch >= 1

func holds(c: Comp, row: int): bool {.inline.} =
  ## Whether the plane holds row `row` of the component now.
  c.resident.samples.holds(row)

func sourceRows(c: Comp, y: int, halved: bool): tuple[near, far: int] {.inline.} =
  ## The rows of the component that output row `y` (0 or more) is made of. With `halved`
  ## rows two output rows share the row `near`, and `far` is its neighbour: above for the
  ## first of the two, below for the second. At the picture's edge a row is its own
  ## neighbour. Without `halved` both are the same row.
  let last = c.ch - 1
  if halved:
    let near = min(y shr 1, last)
    let far =
      if (y and 1) == 0:
        max(near - 1, 0)
      else:
        min(near + 1, last)
    result = (near, far)
  else:
    let near = min(y, last)
    result = (near, near)

func rowStart(c: Comp, row: int): int {.inline.} =
  ## Where row `row` of the component starts in its plane, if the plane holds it.
  c.resident.samples.slot(row) * c.stride

func h1v2Bias(y: int): int {.inline.} =
  ## What `KindH1V2` adds before it divides by 4: 1 and 2 on alternate rows, as libjpeg does,
  ## so that the rounding favours neither direction.
  1 + (y and 1)

# One kernel for each kind, over `openArray` rows (see the interleavers in output.nim: a loop
# that indexes the decoder's `seq` rows stays scalar). 16-bit arithmetic (the sums are at
# most 4088) gives 16 lanes of a 256-bit vector. They run without the compiler's checks:
# each states the lengths it relies on, and `upsampleRow` has tested them.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc copyRow(s: openArray[byte], dst: var openArray[byte]) =
  ## `s` as it is. Relies on `s.len <= dst.len`.
  for x in 0 ..< s.len:
    dst[x] = s[x]

proc h2v1Row(s: openArray[byte], dst: var openArray[byte]) =
  ## Two samples from each of `s`: three parts of it and one of its left, then of its right
  ## neighbour. The outer sample at each end has no neighbour and is a copy.
  ## Relies on `s.len >= 2` and `2 * s.len <= dst.len`.
  let e = s.len - 1
  dst[0] = s[0]
  dst[1] = byte((3'u16 * uint16(s[0]) + uint16(s[1]) + 2) shr 2)
  for x in 1 ..< e:
    let cur = 3'u16 * uint16(s[x])
    dst[2 * x] = byte((cur + uint16(s[x - 1]) + 1) shr 2)
    dst[2 * x + 1] = byte((cur + uint16(s[x + 1]) + 2) shr 2)
  dst[2 * e] = byte((3'u16 * uint16(s[e]) + uint16(s[e - 1]) + 1) shr 2)
  dst[2 * e + 1] = s[e]

proc h2v2Row(near, far: openArray[byte], dst: var openArray[byte]) =
  ## The same across, over columns of three parts `near` and one part `far`: 16 parts in all.
  ## Relies on `near.len >= 2`, `far.len == near.len` and `2 * near.len <= dst.len`.
  template column(x: int): uint16 =
    3'u16 * uint16(near[x]) + uint16(far[x])

  let e = near.len - 1
  dst[0] = byte((4'u16 * column(0) + 8) shr 4)
  dst[1] = byte((3'u16 * column(0) + column(1) + 7) shr 4)
  for x in 1 ..< e:
    let cur = 3'u16 * column(x)
    dst[2 * x] = byte((cur + column(x - 1) + 8) shr 4)
    dst[2 * x + 1] = byte((cur + column(x + 1) + 7) shr 4)
  dst[2 * e] = byte((3'u16 * column(e) + column(e - 1) + 8) shr 4)
  dst[2 * e + 1] = byte((4'u16 * column(e) + 7) shr 4)

proc h1v2Row(near, far: openArray[byte], dst: var openArray[byte], bias: uint16) =
  ## One sample from each column: three parts `near`, one part `far`.
  ## Relies on `far.len == near.len` and `near.len <= dst.len`.
  for x in 0 ..< near.len:
    dst[x] = byte((3'u16 * uint16(near[x]) + uint16(far[x]) + bias) shr 2)

when not defined(jpegChecked):
  {.pop.}

proc repeatRow(s: openArray[byte], xmap: openArray[int32], dst: var openArray[byte]) =
  ## Each output sample is the one of `s` that `xmap` names. Checked, because the indices
  ## are data: one outside `s` leaves its output sample as it is.
  for x in 0 ..< xmap.len:
    let sx = int(xmap[x])
    if sx >= 0 and sx < s.len:
      dst[x] = s[sx]

proc upsampleRow*(
    c: Comp,
    plane: openArray[byte],
    xmap: openArray[int32],
    mcuH, w, y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## Row `y` at output width into `dst`: `w` samples, or `2 * c.cw` for the kinds that
  ## double the width. `mcuH` is the height of a whole MCU in output pixels. Returns
  ## false when nothing was written (the caller then clears the row), as for a row made of
  ## one that the plane does not hold.
  ## Everything the kernels index is tested here first, in a way that cannot overflow. The
  ## kinds that double the width are for components at least 3 samples wide (the caller
  ## chooses), as in libjpeg.
  if not c.fits(plane.len) or y < 0 or w < 1 or w > dst.len:
    return false
  # A slot is below samples.count. With n <= stride the view ends no later than
  # (slot + 1) * stride <= samples.count * stride <= plane.len.
  template samples(start, n: int): untyped =
    plane.toOpenArray(start, start + n - 1)

  case kind
  of KindCopy:
    result = c.holds(y) and w <= c.stride
    if result:
      copyRow(samples(c.rowStart(y), w), dst)
  of KindH2V1:
    let (row, _) = c.sourceRows(y, halved = false)
    result = c.cw >= 3 and 2 * c.cw <= dst.len and c.holds(row)
    if result:
      h2v1Row(samples(c.rowStart(row), c.cw), dst)
  of KindH2V2:
    let (near, far) = c.sourceRows(y, halved = true)
    result = c.cw >= 3 and 2 * c.cw <= dst.len and c.holds(near) and c.holds(far)
    if result:
      h2v2Row(samples(c.rowStart(near), c.cw), samples(c.rowStart(far), c.cw), dst)
  of KindH1V2:
    let (near, far) = c.sourceRows(y, halved = true)
    result = w <= c.stride and c.holds(near) and c.holds(far)
    if result:
      h1v2Row(
        samples(c.rowStart(near), w),
        samples(c.rowStart(far), w),
        dst,
        uint16(h1v2Bias(y)),
      )
  else:
    let row =
      if mcuH >= 1:
        min((y * c.v * c.side) div mcuH, c.ch - 1)
      else:
        -1
    result = xmap.len >= w and c.holds(row)
    if result:
      repeatRow(samples(c.rowStart(row), c.stride), xmap.toOpenArray(0, w - 1), dst)

proc upsampleGuarded*(
    c: Comp,
    plane: openArray[byte],
    blocks: openArray[BlockState],
    y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## The triangle kinds for a picture with missing MCUs: a neighbouring sample
  ## that lies in a missing block is replaced by the sample itself, as at the edge
  ## of the picture, so the garbage of an empty plane never reaches an MCU that is
  ## shown. Plain checked code: such pictures are rare.
  if not c.fits(plane.len) or y < 0 or
      dst.len < (if kind == KindH1V2: c.cw else: 2 * c.cw) or
      blocks.len < c.gridW * c.resident.blocks.count:
    return false
  let rows = c.sourceRows(y, halved = kind != KindH2V1)
  if not c.holds(rows.near) or not c.holds(rows.far):
    return false
  result = true
  # The transform side is a power of two. Compute the shift once per row.
  let shift = fastLog2(c.side)

  # Where the samples of a row start in the plane, and the states of its blocks in theirs.
  # A template: a nested routine would capture `c`, and allocate for it in every call.
  template starts(row: int): tuple[samples, states: int] =
    (c.rowStart(row), c.resident.blocks.slot(row shr shift) * c.gridW)

  let near = starts(rows.near)
  let far = starts(rows.far)
  template ok(x: int, row: tuple[samples, states: int]): bool =
    x >= 0 and x < c.cw and blocks[row.states + (x shr shift)] != missing

  template at(x: int, row: tuple[samples, states: int]): int =
    int(plane[row.samples + x])

  template atOr(x: int, row: tuple[samples, states: int], own: int): int =
    (if ok(x, row): at(x, row) else: own)

  case kind
  of KindH2V1:
    for x in 0 ..< c.cw:
      let cur = at(x, near)
      dst[2 * x] = byte((3 * cur + atOr(x - 1, near, cur) + 1) shr 2)
      dst[2 * x + 1] = byte((3 * cur + atOr(x + 1, near, cur) + 2) shr 2)
  of KindH2V2:
    template column(x: int): int =
      3 * at(x, near) + atOr(x, far, at(x, near))

    template columnOr(x, own: int): int =
      (if ok(x, near): column(x) else: own)

    for x in 0 ..< c.cw:
      let cur = column(x)
      dst[2 * x] = byte((3 * cur + columnOr(x - 1, cur) + 8) shr 4)
      dst[2 * x + 1] = byte((3 * cur + columnOr(x + 1, cur) + 7) shr 4)
  else:
    for x in 0 ..< c.cw:
      let cur = at(x, near)
      dst[x] = byte((3 * cur + atOr(x, far, cur) + h1v2Bias(y)) shr 2)
