## `scanheader` reads the component selectors of a scan header and places the blocks of
## an MCU in their planes, for sequential and progressive scans. Imports `decoderstate`
## and `types`.

import std/importutils
import ./[decoderstate, types]

{.push raises: [].}

privateAccess(JpegDecoder)

type
  ScanSelectors* = object ## The components of a scan, in the order of its header.
    ns*: int ## how many; more than one means the scan is interleaved
    sc*: array[4, int] ## index of each component in the frame
    dcSel*, acSel*: array[4, int] ## Huffman table slots, 0..3

  BlockRect* = object ## Blocks `x ..< x + w` by `y ..< y + h` of a component's plane.
    x*, y*, w*, h*: int

proc readSelectors*(
    d: JpegDecoder, data: openArray[byte], sel: var ScanSelectors
): JpegStatus =
  ## Reads the selectors of the scan header at `d.sosA ..< d.sosB` and checks its length.
  ## Whether the selected tables exist, and the three bytes after the selectors, are
  ## for the caller to check.
  let a = d.sosA
  let b = d.sosB
  if b - a < 1:
    return jsBadScan
  let ns = int(data[a])
  if ns < 1 or ns > d.ncomp or b - a != 1 + 2 * ns + 3:
    return jsBadScan
  var blocks = 0
  for i in 0 ..< ns:
    let id = int(data[a + 1 + 2 * i])
    var ci = -1
    for j in 0 ..< d.ncomp:
      if d.comps[j].id == id:
        ci = j
    for j in 0 ..< i:
      if sel.sc[j] == ci:
        ci = -1
    if ci < 0:
      return jsBadScan # not in the frame, or repeated in this scan
    sel.sc[i] = ci
    sel.dcSel[i] = int(data[a + 2 + 2 * i]) shr 4
    sel.acSel[i] = int(data[a + 2 + 2 * i]) and 15
    if sel.dcSel[i] > 3 or sel.acSel[i] > 3:
      return jsBadScan
    blocks += d.comps[ci].h * d.comps[ci].v
  if ns > 1 and blocks > 10:
    return jsBadScan
  sel.ns = ns
  result = jsOk

proc mcuCount*(d: JpegDecoder, sel: ScanSelectors): int =
  ## How many MCUs the scan has. In a scan of one component an MCU is one block, and
  ## the blocks that only pad the frame's MCUs are not sent.
  if sel.ns > 1:
    d.mcusX * d.mcusY
  else:
    d.comps[sel.sc[0]].bw * d.comps[sel.sc[0]].bh

proc mcuBlocks*(d: JpegDecoder, sel: ScanSelectors, i, m: int): BlockRect {.inline.} =
  ## The blocks that the scan's `i`-th component has in MCU `m`.
  let ci = sel.sc[i]
  if sel.ns > 1:
    let w = d.comps[ci].h
    let h = d.comps[ci].v
    BlockRect(x: (m mod d.mcusX) * w, y: (m div d.mcusX) * h, w: w, h: h)
  else:
    let bw = d.comps[ci].bw
    BlockRect(x: m mod bw, y: m div bw, w: 1, h: 1)

proc markMcu*(d: var JpegDecoder, sel: ScanSelectors, m: int, state: BlockState) =
  ## Gives every block of MCU `m` the state `state`.
  for i in 0 ..< sel.ns:
    let ci = sel.sc[i]
    let gridW = d.comps[ci].gridW
    let at = mcuBlocks(d, sel, i, m)
    for y in at.y ..< at.y + at.h:
      for x in at.x ..< at.x + at.w:
        d.states[ci][y * gridW + x] = state
