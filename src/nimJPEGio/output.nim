## `output` writes rows to the caller's buffer and fills the MCUs that are missing.
## Imports `colour`, `decoderstate`, `layout`, `types`, and `upsampling`.

import std/importutils
import ./[colour, decoderstate, layout, types, upsampling]

{.push raises: [].}

privateAccess(JpegDecoder)

type RowPlan* = object ## How the rows of the components become picture rows.
  kinds: array[4, int] ## one of upsampling's kinds for each component
  reachesOver*: bool
    ## a component is enlarged up and down with the triangle filter: the first and the last
    ## picture row of an MCU row then take samples from the MCU row beside it
  chans, stride: int ## bytes of a pixel, and from one row to the next
  rowBytes*: int ## bytes of the pixels in a row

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
  var starts: array[4, int] # of the row's blocks in each component's states
  for i, c in comps:
    starts[i] = c.resident.blocks.slot(mcuRow * c.v) * c.gridW
  for mx in 0 ..< mcus.len:
    var state = good
    for i, c in comps:
      for by in 0 ..< c.v:
        for bx in 0 ..< c.h:
          state = min(state, blocks[i][starts[i] + by * c.gridW + mx * c.h + bx])
    mcus[mx] = state

func mcusOf(d: JpegDecoder, mcuRow: int): Slice[int] {.inline.} =
  ## The places in `mcuStates` of the MCUs of a row that the store holds.
  let first = d.mcuRows.slot(mcuRow) * d.mcusX
  first .. first + d.mcusX - 1

proc judgeMcuRow*(d: var JpegDecoder, mcuRow: int): int =
  ## Finds the state of every MCU of a row, once its last scan is decoded, and returns how
  ## many are good. Before that no picture row that `mcuRow` has a part in can be written.
  ## A row that the store does not hold has none.
  result = 0
  if d.mcuRows.holds(mcuRow):
    let mcus = d.mcusOf(mcuRow)
    markMcuRow(
      d.comps.toOpenArray(0, d.ncomp - 1),
      d.states,
      mcuRow,
      d.mcuStates.toOpenArray(mcus.a, mcus.b),
    )
    var valid = true
    for i in mcus:
      case d.mcuStates[i]
      of missing, leftOut:
        valid = false
      of guess:
        discard
      of good:
        inc result
    d.rowValid[d.mcuRows.slot(mcuRow)] = valid

func anyMissing*(d: JpegDecoder, mcuRow: int): bool =
  ## Whether an MCU is missing in a row that is held and judged. Above and below the
  ## picture none is.
  mcuRow in 0 ..< d.mcusY and not d.rowValid[d.mcuRows.slot(mcuRow)]

func planRows*(d: JpegDecoder): RowPlan =
  ## Chooses how each component is enlarged and where the rows go. It needs the geometry of
  ## the picture and no store, whose size can so depend on the plan.
  # Compare samples per MCU with output pixels per MCU before edge rounding.
  # libjpeg drops the triangle filter when a block becomes one sample, so do the same.
  let fancy = d.opts.fancy and d.opts.scale != jscEighth
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    let sw = c.h * c.side
    let sh = c.v * c.side
    result.kinds[i] =
      if sw == d.mcuW and sh == d.mcuH:
        KindCopy
      elif fancy and d.mcuW == 2 * sw and d.mcuH == sh and c.cw > 2:
        KindH2V1
      elif fancy and d.mcuW == 2 * sw and d.mcuH == 2 * sh and c.cw > 2:
        KindH2V2
      elif fancy and d.mcuW == sw and d.mcuH == 2 * sh:
        KindH1V2
      else:
        KindRepeat
  result.reachesOver = KindH2V2 in result.kinds or KindH1V2 in result.kinds
  result.chans = outputChannels(d.info, d.opts.output)
  result.rowBytes = d.outW * result.chans
  result.stride = if d.opts.stride == 0: result.rowBytes else: d.opts.stride

func rowsThatFit*(plan: RowPlan, size: int): int =
  ## How many whole picture rows a buffer of `size` bytes holds. The last one needs no
  ## padding behind it.
  if size < plan.rowBytes:
    0
  else:
    1 + (size - plan.rowBytes) div plan.stride

proc prepareRows*(d: var JpegDecoder, plan: RowPlan) =
  ## Sizes the buffers of the output, for the MCU rows that the store holds.
  d.mcuStates.setLen(d.mcusX * d.mcuRows.count)
  d.rowValid.setLen(d.mcuRows.count)
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    d.rows[i].setLen(d.outW + c.side)
    if plan.kinds[i] == KindRepeat:
      d.xmaps[i].setLen(d.outW)
      for x in 0 ..< d.outW:
        d.xmaps[i][x] = int32(min((x * c.h * c.side) div d.mcuW, c.cw - 1))

proc emitRow(
    d: var JpegDecoder,
    kinds: array[4, int],
    nearMissing: bool,
    y: int,
    dst: var openArray[byte],
    offset: int,
) =
  ## Writes picture row `y` to `dst` at `offset`. `nearMissing` says whether an MCU is
  ## missing in a row of MCUs that smooth enlarging takes samples of this row from.
  let w = d.outW
  let n = d.ncomp
  let model = d.model
  let output = d.opts.output
  for i in 0 ..< n:
    var wrote = false
    if nearMissing and kinds[i] >= KindH2V1 and kinds[i] <= KindH1V2:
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
    if state < guess:
      let x0 = mx * mcuW
      let x1 = min(w, x0 + mcuW)
      if x0 < x1 and offset + x1 * chans <= dst.len:
        for x in x0 ..< x1:
          for j in 0 ..< chans:
            dst[offset + x * chans + j] =
              if alpha and j == 3: opts.fillAlpha else: opts.fill

func readyRows*(d: JpegDecoder, plan: RowPlan, judged: int): int =
  ## How many picture rows, from the top, can be written once the first `judged` MCU rows
  ## are judged. The last one waits for the next MCU row if it takes samples from there.
  result = min(judged * d.mcuH, d.outH)
  if result in 1 ..< d.outH and plan.reachesOver:
    dec result

proc emitMcuRow(
    d: var JpegDecoder,
    plan: RowPlan,
    mcuRow: int,
    rows, batch: Slice[int],
    dst: var openArray[byte],
) =
  ## Writes the picture rows `rows` of `batch`, which lie in MCU row `mcuRow` and are ready.
  ## Writes nothing if the store does not hold that MCU row.
  if d.mcuRows.holds(mcuRow):
    let firstY = mcuRow * d.mcuH
    let here = d.anyMissing(mcuRow)
    for y in rows:
      # From the picture row alone, wherever its samples lie in the planes.
      let line =
        if d.opts.bottomUp:
          batch.b - y
        else:
          y - batch.a
      let offset = line * plan.stride
      # The MCU row above is looked at for the first picture row alone, and the one below
      # for the last. They can share a slot, and only then is it sure to be theirs.
      let above = plan.reachesOver and y == firstY and d.anyMissing(mcuRow - 1)
      let below =
        plan.reachesOver and y == firstY + d.mcuH - 1 and d.anyMissing(mcuRow + 1)
      let nearMissing = here or above or below
      emitRow(d, plan.kinds, nearMissing, y, dst, offset)
      if here:
        let mcus = d.mcusOf(mcuRow)
        fillMissingMcus(
          d.mcuStates.toOpenArray(mcus.a, mcus.b),
          d.opts,
          d.outW,
          d.mcuW,
          plan.chans,
          dst,
          offset,
        )

proc emitRows*(
    d: var JpegDecoder, plan: RowPlan, rows, batch: Slice[int], dst: var openArray[byte]
) =
  ## Writes the picture rows `rows`, which are ready. Relies on `dst` holding the picture
  ## rows `batch`, of which they are a part, at the distance and in the order of the options.
  var y = rows.a
  while y <= rows.b:
    let mcuRow = y div d.mcuH
    let next = min((mcuRow + 1) * d.mcuH, rows.b + 1)
    emitMcuRow(d, plan, mcuRow, y .. next - 1, batch, dst)
    y = next
