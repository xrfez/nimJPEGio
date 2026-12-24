## `output` writes rows to the caller's buffer and fills damaged regions.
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
    of joRgb: 3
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
  if o < 0 or w < 0 or o + w * chans > dst.len or nin < need or nin > 4 or nin == 2 or
      (output == joStored and nin != 1 and nin != 3 and nin != 4) or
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

proc countGoodMcus(d: var JpegDecoder, anyBad: var bool): int =
  d.valid.setLen(d.mcusX * d.mcusY)
  d.rowValid.setLen(d.mcusY)
  result = 0
  anyBad = false
  for my in 0 ..< d.mcusY:
    d.rowValid[my] = true
    for mx in 0 ..< d.mcusX:
      var good = true
      for i in 0 ..< d.ncomp:
        let c = d.comps[i]
        for by in 0 ..< c.v:
          for bx in 0 ..< c.h:
            if not d.done[i][(my * c.v + by) * c.gridW + mx * c.h + bx]:
              good = false
      d.valid[my * d.mcusX + mx] = good
      if good:
        inc result
      else:
        d.rowValid[my] = false
        anyBad = true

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

proc emit*(d: var JpegDecoder, dst: var openArray[byte]): int =
  ## Writes the picture at the selected scale and returns the number of good MCUs.
  let w = d.outW
  let n = d.ncomp
  let chans = outputChannels(d.info, d.opts.output)
  let rowBytes = w * chans
  var anyBad: bool
  result = countGoodMcus(d, anyBad)
  let kinds = prepareRows(d)
  let model = d.model
  let stored = d.opts.output == joStored
  for y in 0 ..< d.outH:
    for i in 0 ..< n:
      var wrote = false
      if anyBad and kinds[i] >= KindH2V1 and kinds[i] <= KindH1V2:
        wrote =
          upsampleGuarded(d.comps[i], d.planes[i], d.done[i], y, kinds[i], d.rows[i])
      else:
        wrote = upsampleRow(
          d.comps[i], d.planes[i], d.xmaps[i], d.mcuH, w, y, kinds[i], d.rows[i]
        )
      if not wrote:
        for j in 0 ..< d.rows[i].len:
          d.rows[i][j] = 0 # never a stale row
    var cur = model
    if not stored:
      if model == jcYCbCr and d.opts.output == joGrey:
        cur = jcGrey # the luma is the grey picture
      elif model == jcYCbCr:
        yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, false)
        cur = jcRgb
      elif model == jcYcck:
        yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, true)
        cur = jcCmyk
      if cur == jcCmyk and d.opts.output != joCmyk:
        cmykToRgb(d.rows[0], d.rows[1], d.rows[2], d.rows[3], w, d.inverted)
        cur = jcRgb
    pack(d.rows, n, cur, d.opts.output, w, dst, y * rowBytes)
    let my = y div d.mcuH
    if my < d.mcusY and not d.rowValid[my]:
      for mx in 0 ..< d.mcusX:
        if not d.valid[my * d.mcusX + mx]:
          let x0 = mx * d.mcuW
          let x1 = min(w, x0 + d.mcuW)
          let o = y * rowBytes
          if x0 < x1 and o + x1 * chans <= dst.len:
            for x in x0 ..< x1:
              for j in 0 ..< chans:
                dst[o + x * chans + j] =
                  if d.opts.output == joRgba and j == 3:
                    d.opts.fillAlpha
                  else:
                    d.opts.fill
