## `output` writes rows to the caller's buffer and fills the MCUs that are missing.
## Imports `colour`, `decoderstate`, `types`, and `upsampling`.

import std/importutils
import ./[colour, decoderstate, types, upsampling]

{.push raises: [].}

privateAccess(JpegDecoder)

# The row interleavers. Each is its own proc over `openArray` rows and a `var openArray`
# output, with the checks off (the caller `pack` has tested every length): a loop that
# indexes the decoder's `seq` rows directly reloads their data pointers after every store
# and stays scalar, one over `openArray` parameters gets packed shuffles.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc copyRow(r0: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + x] = r0[x]

proc lumaRow(r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + x] = byte(
      (77'i32 * int32(r0[x]) + 150'i32 * int32(r1[x]) + 29'i32 * int32(r2[x]) + 128) shr
        8
    )

proc interleave2(r0, r1: openArray[byte], dst: var openArray[byte], o, w: int) =
  ## Relies on `w <= r0.len`, `w <= r1.len` and `o + 2 * w <= dst.len`.
  for x in 0 ..< w:
    dst[o + 2 * x] = r0[x]
    dst[o + 2 * x + 1] = r1[x]

proc interleave3(r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + 3 * x] = r0[x]
    dst[o + 3 * x + 1] = r1[x]
    dst[o + 3 * x + 2] = r2[x]

proc interleave4(r0, r1, r2, r3: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + 4 * x] = r0[x]
    dst[o + 4 * x + 1] = r1[x]
    dst[o + 4 * x + 2] = r2[x]
    dst[o + 4 * x + 3] = r3[x]

proc interleaveOpaque(
    r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int
) =
  for x in 0 ..< w:
    dst[o + 4 * x] = r0[x]
    dst[o + 4 * x + 1] = r1[x]
    dst[o + 4 * x + 2] = r2[x]
    dst[o + 4 * x + 3] = 255

when not defined(jpegChecked):
  {.pop.}

proc pack(
    rows: array[4, seq[byte]],
    nin: int,
    model: JpegColour,
    output: JpegOutput,
    w: int,
    dst: var openArray[byte],
    o: int,
) =
  ## Interleaves `w` pixels of the converted rows into `dst` at `o`.
  let nout =
    case output
    of joGrey: 1
    of joRgb, joBgr: 3
    else: 4
  let chans = if output == joStored: nin else: nout
  # the rows the unchecked loops below read
  let need =
    case output
    of joStored:
      nin
    of joCmyk:
      4
    else:
      (if model == jcGrey: 1 else: 3)
  if o < 0 or w < 0 or o + w * chans > dst.len or nin < need or nin notin 1 .. 4 or
      (output == joCmyk and nin != 4):
    return
  for i in 0 ..< nin:
    if rows[i].len < w:
      return
  case output
  of joStored, joCmyk:
    case nin
    of 1:
      copyRow(rows[0], dst, o, w)
    of 2:
      interleave2(rows[0], rows[1], dst, o, w)
    of 3:
      interleave3(rows[0], rows[1], rows[2], dst, o, w)
    else:
      interleave4(rows[0], rows[1], rows[2], rows[3], dst, o, w)
  of joGrey:
    if model == jcGrey:
      copyRow(rows[0], dst, o, w)
    else:
      lumaRow(rows[0], rows[1], rows[2], dst, o, w)
  of joRgb, joRgba:
    let g = if model == jcGrey: 0 else: 1 # grey: the one row three times
    if output == joRgba:
      interleaveOpaque(rows[0], rows[g], rows[2 * g], dst, o, w)
    else:
      interleave3(rows[0], rows[g], rows[2 * g], dst, o, w)
  of joBgr, joBgra:
    let g = if model == jcGrey: 0 else: 1
    if output == joBgra:
      interleaveOpaque(rows[2 * g], rows[g], rows[0], dst, o, w)
    else:
      interleave3(rows[2 * g], rows[g], rows[0], dst, o, w)

proc markMcuRow(
    comps: openArray[Comp],
    blocks: array[4, seq[BlockState]],
    mcuRow: int,
    mcus: var openArray[BlockState],
) =
  ## Gives each MCU of one row the worst state among its blocks, in every component.
  for mx in 0 ..< mcus.len:
    var state = good
    for i, c in comps:
      for by in 0 ..< c.v:
        for bx in 0 ..< c.h:
          state = min(state, blocks[i][(mcuRow * c.v + by) * c.gridW + mx * c.h + bx])
    mcus[mx] = state

proc markMcus(d: var JpegDecoder, anyMissing: var bool): int =
  ## Finds the state of every MCU and whether one is missing. Returns how many are good.
  # Interpolation can need flags from neighbouring MCU rows.
  d.mcuStates.setLen(d.mcusX * d.heldMcuRows)
  d.rowValid.setLen(d.heldMcuRows)
  result = 0
  anyMissing = false
  for my in 0 ..< d.heldMcuRows:
    let first = my * d.mcusX
    markMcuRow(
      d.comps.toOpenArray(0, d.ncomp - 1),
      d.states,
      my,
      d.mcuStates.toOpenArray(first, first + d.mcusX - 1),
    )
    d.rowValid[my] = true
    for mx in first ..< first + d.mcusX:
      case d.mcuStates[mx]
      of missing:
        d.rowValid[my] = false
      of guess:
        discard
      of good:
        inc result
    anyMissing = anyMissing or not d.rowValid[my]

proc prepareRows(d: var JpegDecoder): array[4, int] =
  ## Compare samples per MCU with output pixels per MCU before edge rounding.
  # libjpeg drops the triangle filter when a block becomes one sample, so do the same.
  let fancy = d.opts.fancy and d.opts.scale != jscEighth
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    let sw = c.h * c.side
    let sh = c.v * c.side
    d.rows[i].setLen(d.outW + c.side)
    if sw == d.mcuW and sh == d.mcuH:
      result[i] = KindCopy
    elif fancy and d.mcuW == 2 * sw and d.mcuH == sh and c.cw > 2:
      result[i] = KindH2V1
    elif fancy and d.mcuW == 2 * sw and d.mcuH == 2 * sh and c.cw > 2:
      result[i] = KindH2V2
    elif fancy and d.mcuW == sw and d.mcuH == 2 * sh:
      result[i] = KindH1V2
    else:
      result[i] = KindRepeat
      d.xmaps[i].setLen(d.outW)
      for x in 0 ..< d.outW:
        d.xmaps[i][x] = int32(min((x * sw) div d.mcuW, c.cw - 1))

proc emitRow(
    d: var JpegDecoder,
    kinds: array[4, int],
    anyMissing: bool,
    y: int,
    dst: var openArray[byte],
    offset: int,
) =
  let w = d.outW
  let n = d.ncomp
  let model = d.model
  let output = d.opts.output
  for i in 0 ..< n:
    var wrote = false
    if anyMissing and kinds[i] >= KindH2V1 and kinds[i] <= KindH1V2:
      wrote =
        upsampleGuarded(d.comps[i], d.planes[i], d.states[i], y, kinds[i], d.rows[i])
    else:
      wrote = upsampleRow(
        d.comps[i], d.planes[i], d.xmaps[i], d.mcuH, w, y, kinds[i], d.rows[i]
      )
    if not wrote:
      for j in 0 ..< d.rows[i].len:
        d.rows[i][j] = 0 # never a stale row
  var cur = model
  if output != joStored:
    if model in {jcYCbCr, jcDefault} and output == joGrey:
      cur = jcGrey # the luma, or the first of two components, is the grey picture
    elif model == jcYCbCr:
      yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, false)
      cur = jcRgb
    elif model == jcYcck:
      yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, true)
      cur = jcCmyk
    if cur == jcCmyk and output != joCmyk:
      cmykToRgb(d.rows[0], d.rows[1], d.rows[2], d.rows[3], w, d.inverted)
      cur = jcRgb
  pack(d.rows, n, cur, output, w, dst, offset)

proc fillMissingMcus(
    mcus: openArray[BlockState],
    opts: JpegOptions,
    w, mcuW, chans: int,
    dst: var openArray[byte],
    offset: int,
) =
  let alpha = opts.output in {joRgba, joBgra}
  for mx, state in mcus:
    if state == missing:
      let x0 = mx * mcuW
      let x1 = min(w, x0 + mcuW)
      if x0 < x1 and offset + x1 * chans <= dst.len:
        for x in x0 ..< x1:
          for j in 0 ..< chans:
            dst[offset + x * chans + j] =
              if alpha and j == 3: opts.fillAlpha else: opts.fill

proc emit*(d: var JpegDecoder, dst: var openArray[byte]): int =
  ## Writes the picture at the selected scale and returns the number of good MCUs.
  ## Relies on `dst` holding every row at the distance and in the order of the options.
  let w = d.outW
  let chans = outputChannels(d.info, d.opts.output)
  let stride =
    if d.opts.stride == 0:
      w * chans
    else:
      d.opts.stride
  var anyMissing: bool
  result = markMcus(d, anyMissing)
  let kinds = prepareRows(d)
  for my in 0 ..< d.heldMcuRows:
    let firstY = (d.firstMcuRow + my) * d.mcuH
    let whole = d.rowValid[my]
    for y in firstY ..< min(firstY + d.mcuH, d.outH):
      # From the picture row alone, wherever its samples lie in the planes.
      let offset = (if d.opts.bottomUp: d.outH - 1 - y else: y) * stride
      emitRow(d, kinds, anyMissing, y, dst, offset)
      if not whole:
        let first = my * d.mcusX
        fillMissingMcus(
          d.mcuStates.toOpenArray(first, first + d.mcusX - 1),
          d.opts,
          w,
          d.mcuW,
          chans,
          dst,
          offset,
        )
