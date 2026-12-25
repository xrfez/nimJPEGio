## A small JPEG encoder for tests and benchmarks: baseline (sequential) and progressive
## streams of one to three components, any integer subsampling, restart intervals, Huffman
## tables made from the picture's own symbol counts. It is slow and plain on purpose; its
## output is checked by decoding it with the module under test.
##
## `encodeJpeg(spec, pix)` takes interleaved samples (grey, two components that are stored as
## they are, or RGB for three).
## Progressive scripts: `skProgressive` is the libjpeg style (DC first with a point
## transform, AC first scans, then DC and AC refinement), `skProgressivePlain` has no
## successive approximation (one DC scan, one AC scan per component).
##
## The transform is in float, and its last bits depend on how a compiler orders and
## fuses the arithmetic. Each result is brought to a multiple of 2^-20 before it is
## quantised, so that a tie (x.5 of the quantiser) is exact and always rounds the same way.

import std/math

type
  ScriptKind* = enum
    skSequential
    skProgressive
    skProgressivePlain

  JpegSpec* = object
    width*, height*: int
    comps*: int ## 1 (grey), 2 (stored as given) or 3 (RGB converted to YCbCr)
    h*, v*: array[3, int] ## sampling factors; the largest must be a multiple of each
    script*: ScriptKind
    restart*: int ## MCUs between restart markers, 0: none
    quality*: int ## 1..100 (the libjpeg scale on the standard tables)
    nudge*: int
      ## for tests: move every float sum of the transform one unit in the last place up
      ## (1) or down (-1), which must not change the stream

  HTab = object
    bits: array[17, int]
    vals: seq[byte]
    code: array[256, uint16]
    size: array[256, uint8]

  Scan = object
    comps: seq[int]
    ss, se, ah, al: int

  Enc = object
    spec: JpegSpec
    hmax, vmax, mcusX, mcusY: int
    gridW, gridH, bw, bh: array[3, int]
    coefs: array[3, seq[int16]] ## zigzag order, block after block, the padded grid
    quant: array[2, array[64, int]] ## natural order
    buf: seq[byte]
    acc: uint64
    nacc: int
    counting: bool
    freq: array[8, array[257, int]]
    tabs: array[8, HTab]
    eobrun: int
    pend, blockBits: seq[byte]

const
  Zig = [
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41,
    34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23,
    30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
  ]
  StdLum = [
    16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40,
    57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24,
    35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98,
    112, 100, 103, 99,
  ]
  StdChr = [
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99,
    99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99,
  ]

func ceilDiv(a, b: int): int =
  (a + b - 1) div b

func bitLen(x: int): int =
  var v = x
  while v > 0:
    inc result
    v = v shr 1

# ------------------------------------------------------------------ Huffman tables

proc genTable(freq: array[257, int]): HTab =
  ## Optimal code lengths limited to 16 bits (T.81 K.2, as libjpeg does it); the reserved
  ## code point 256 keeps the all-ones code unused.
  var f = freq
  f[256] = 1
  var size: array[257, int]
  var others: array[257, int]
  for i in 0 .. 256:
    others[i] = -1
  while true:
    var c1 = -1
    var v = high(int)
    for i in 0 .. 256:
      if f[i] != 0 and f[i] <= v:
        v = f[i]
        c1 = i
    var c2 = -1
    v = high(int)
    for i in 0 .. 256:
      if f[i] != 0 and f[i] <= v and i != c1:
        v = f[i]
        c2 = i
    if c2 < 0:
      break
    f[c1] += f[c2]
    f[c2] = 0
    inc size[c1]
    while others[c1] >= 0:
      c1 = others[c1]
      inc size[c1]
    others[c1] = c2
    inc size[c2]
    while others[c2] >= 0:
      c2 = others[c2]
      inc size[c2]
  var bits: array[34, int]
  for i in 0 .. 256:
    if size[i] > 0:
      inc bits[min(size[i], 33)]
  for i in countdown(33, 17):
    while bits[i] > 0:
      var j = i - 2
      while bits[j] == 0:
        dec j
      bits[i] -= 2
      bits[i - 1] += 1
      bits[j + 1] += 2
      bits[j] -= 1
  var i = 16
  while bits[i] == 0:
    dec i
  dec bits[i]
  for l in 1 .. 16:
    result.bits[l] = bits[l]
  for l in 1 .. 33:
    for s in 0 .. 255:
      if size[s] == l:
        result.vals.add byte(s)
  var code = 0
  var k = 0
  for l in 1 .. 16:
    for _ in 0 ..< result.bits[l]:
      let s = int(result.vals[k])
      result.code[s] = uint16(code)
      result.size[s] = uint8(l)
      inc code
      inc k
    code = code shl 1

# ------------------------------------------------------------------ bit output

proc putBits(e: var Enc, v, n: int) =
  if not e.counting and n > 0:
    e.acc = (e.acc shl n) or (uint64(v) and ((1'u64 shl n) - 1))
    e.nacc += n
    while e.nacc >= 8:
      let b = byte((e.acc shr (e.nacc - 8)) and 255)
      e.buf.add b
      if b == 0xFF:
        e.buf.add 0
      e.nacc -= 8

proc flushBits(e: var Enc) =
  if not e.counting and e.nacc > 0:
    e.putBits(0x7F, 8 - e.nacc)
  e.nacc = 0
  e.acc = 0

proc putSym(e: var Enc, slot, sym: int) =
  if e.counting:
    inc e.freq[slot][sym]
  else:
    e.putBits(int(e.tabs[slot].code[sym]), int(e.tabs[slot].size[sym]))

proc putSeg(e: var Enc, marker: int, body: openArray[byte]) =
  e.buf.add 0xFF
  e.buf.add byte(marker)
  e.buf.add byte((body.len + 2) shr 8)
  e.buf.add byte((body.len + 2) and 255)
  e.buf.add body

# ------------------------------------------------------------------ blocks

proc emitEobrun(e: var Enc, slot: int) =
  if e.eobrun > 0:
    let nb = bitLen(e.eobrun) - 1
    e.putSym(slot, nb shl 4)
    if nb > 0:
      e.putBits(e.eobrun and ((1 shl nb) - 1), nb)
    e.eobrun = 0
    for b in e.pend:
      e.putBits(int(b), 1)
    e.pend.setLen 0

proc codeBlock(e: var Enc, sc: Scan, ci, base: int, pred: var array[3, int]) =
  let c = addr e.coefs[ci]
  let dcSlot = if e.spec.script == skSequential and ci > 0: 1 else: 0
  let acSlot = 4 + dcSlot
  template co(k: int): int =
    int(c[][base + k])

  if e.spec.script == skSequential:
    let diff = co(0) - pred[ci]
    pred[ci] = co(0)
    let nb = bitLen(abs diff)
    e.putSym(dcSlot, nb)
    e.putBits(
      if diff < 0:
        diff - 1
      else:
        diff,
      nb,
    )
    var r = 0
    for k in 1 .. 63:
      let t = co(k)
      if t == 0:
        inc r
      else:
        while r > 15:
          e.putSym(acSlot, 0xF0)
          r -= 16
        let n = bitLen(abs t)
        e.putSym(acSlot, (r shl 4) or n)
        e.putBits(
          if t < 0:
            t - 1
          else:
            t,
          n,
        )
        r = 0
    if r > 0:
      e.putSym(acSlot, 0)
  elif sc.ss == 0:
    if sc.ah == 0:
      let v = co(0) shr sc.al
      let diff = v - pred[ci]
      pred[ci] = v
      let nb = bitLen(abs diff)
      e.putSym(0, nb)
      e.putBits(
        if diff < 0:
          diff - 1
        else:
          diff,
        nb,
      )
    else:
      e.putBits((co(0) shr sc.al) and 1, 1)
  elif sc.ah == 0:
    var r = 0
    for k in sc.ss .. sc.se:
      var t = co(k)
      var t2 = t
      if t < 0:
        t = (-t) shr sc.al
        t2 = not t
      else:
        t = t shr sc.al
        t2 = t
      if t == 0:
        inc r
      else:
        e.emitEobrun(4)
        while r > 15:
          e.putSym(4, 0xF0)
          r -= 16
        let n = bitLen(t)
        e.putSym(4, (r shl 4) or n)
        e.putBits(t2, n)
        r = 0
    if r > 0:
      inc e.eobrun
      if e.eobrun == 0x7FFF:
        e.emitEobrun(4)
  else:
    var absv: array[64, int]
    var last = 0
    for k in sc.ss .. sc.se:
      absv[k] = abs(co(k)) shr sc.al
      if absv[k] == 1:
        last = k
    var r = 0
    e.blockBits.setLen 0
    for k in sc.ss .. sc.se:
      let t = absv[k]
      if t == 0:
        inc r
      else:
        while r > 15 and k <= last:
          e.emitEobrun(4)
          e.putSym(4, 0xF0)
          r -= 16
          for b in e.blockBits:
            e.putBits(int(b), 1)
          e.blockBits.setLen 0
        if t > 1:
          e.blockBits.add byte(t and 1)
        else:
          e.emitEobrun(4)
          e.putSym(4, (r shl 4) or 1)
          e.putBits(if co(k) < 0: 0 else: 1, 1)
          for b in e.blockBits:
            e.putBits(int(b), 1)
          e.blockBits.setLen 0
          r = 0
    if r > 0 or e.blockBits.len > 0:
      inc e.eobrun
      e.pend.add e.blockBits
      e.blockBits.setLen 0
      if e.eobrun == 0x7FFF or e.pend.len > 900:
        e.emitEobrun(4)

proc codeScan(e: var Enc, sc: Scan) =
  ## One pass over the scan's data (symbol counting or writing).
  e.eobrun = 0
  e.pend.setLen 0
  var pred: array[3, int]
  let inter = sc.comps.len > 1
  var total = e.mcusX * e.mcusY
  if not inter:
    total = e.bw[sc.comps[0]] * e.bh[sc.comps[0]]
  var rst = 0
  for m in 0 ..< total:
    if e.spec.restart > 0 and m > 0 and m mod e.spec.restart == 0:
      e.emitEobrun(4)
      e.flushBits()
      if not e.counting:
        e.buf.add 0xFF
        e.buf.add byte(0xD0 + rst)
      rst = (rst + 1) and 7
      pred = [0, 0, 0]
    for ci in sc.comps:
      if inter:
        for by in 0 ..< e.spec.v[ci]:
          for bx in 0 ..< e.spec.h[ci]:
            let x = (m mod e.mcusX) * e.spec.h[ci] + bx
            let y = (m div e.mcusX) * e.spec.v[ci] + by
            e.codeBlock(sc, ci, (y * e.gridW[ci] + x) * 64, pred)
      else:
        let x = m mod e.bw[ci]
        let y = m div e.bw[ci]
        e.codeBlock(sc, ci, (y * e.gridW[ci] + x) * 64, pred)
  e.emitEobrun(4)
  e.flushBits()

# ------------------------------------------------------------------ transform

func cosSixteenth(k: int): float =
  ## `cos(k * PI / 16)` for `k >= 0` from literals: the C library's `cos` may differ in
  ## the last bit between systems, and a stream made here must not.
  const Quarter = [
    1.0, 0.9807852804032304, 0.9238795325112867, 0.8314696123025452, 0.7071067811865476,
    0.5555702330196022, 0.3826834323650898, 0.1950903220161283, 0.0,
  ]
  let a = min(k mod 32, 32 - k mod 32)
  if a <= 8:
    Quarter[a]
  else:
    -Quarter[16 - a]

proc nextafter(x, toward: cdouble): cdouble {.importc, header: "<math.h>".}

func nudged(s: float, ulps: int): float =
  if ulps == 0:
    s
  else:
    nextafter(s, float(ulps) * Inf)

func planeSample(sum: float, count: int): float32 =
  # The mean of `count` pixels, brought to a multiple of 2^-10. Weights have 6 decimals
  # at most, so the mean is k / (10^6 * count) for a whole k. The snapping turns at odd
  # multiples of 2^-11. To lie on one, k * 2^11 = odd * 2^6 * 5^6 * count would have to
  # hold, but sampling factors of 1 to 4 give `count` 4 factors of 2 at most, one too few.
  const Grid = float(1 shl 10)
  float32(round(sum / float(count) * Grid) / Grid)

func quantised(s: float, q: int): int16 =
  # The noise in `s` is near 1e-12. Results of frequencies 0 and 4 (DC among them) are
  # multiples of 2^-13, as the plane holds multiples of 2^-10: on this grid, so 2^-21
  # from where the snapping turns. Any other result changes only if it lies within the
  # noise of a tie -+ 2^-21, a chance of about 1e-11 a coefficient.
  const Grid = float(1 shl 20)
  let snapped = round(s * Grid) / Grid
  int16(clamp(int(round(snapped / float(q))), -32767, 32767))

proc transform(e: var Enc, pix: openArray[byte]) =
  let sp = e.spec
  var cm: array[8, array[8, float]]
  for u in 0 .. 7:
    for x in 0 .. 7:
      cm[u][x] =
        (if u == 0: 1.0 / sqrt(2.0) else: 1.0) * 0.5 * cosSixteenth((2 * x + 1) * u)
  let scale =
    if sp.quality < 50:
      5000 div max(sp.quality, 1)
    else:
      200 - 2 * sp.quality
  for t in 0 .. 1:
    for k in 0 .. 63:
      let base =
        if t == 0:
          StdLum[k]
        else:
          StdChr[k]
      e.quant[t][k] = clamp((base * scale + 50) div 100, 1, 255)
  for ci in 0 ..< sp.comps:
    let fx = e.hmax div sp.h[ci]
    let fy = e.vmax div sp.v[ci]
    let pw = e.gridW[ci] * 8
    let ph = e.gridH[ci] * 8
    var plane = newSeq[float32](pw * ph)
    for py in 0 ..< ph:
      for px in 0 ..< pw:
        var s = 0.0
        for j in 0 ..< fy:
          for i in 0 ..< fx:
            let x = min(px * fx + i, sp.width - 1)
            let y = min(py * fy + j, sp.height - 1)
            if sp.comps < 3:
              s += float(pix[(y * sp.width + x) * sp.comps + ci])
            else:
              let o = (y * sp.width + x) * 3
              let r = float(pix[o])
              let g = float(pix[o + 1])
              let b = float(pix[o + 2])
              s += (
                case ci
                of 0: 0.299 * r + 0.587 * g + 0.114 * b
                of 1: -0.168736 * r - 0.331264 * g + 0.5 * b + 128.0
                else:
                  0.5 * r - 0.418688 * g - 0.081312 * b + 128.0
              )
        plane[py * pw + px] = planeSample(nudged(s, sp.nudge), fx * fy)
    e.coefs[ci] = newSeq[int16](e.gridW[ci] * e.gridH[ci] * 64)
    let q = addr e.quant[if ci == 0: 0 else: 1]
    for by in 0 ..< e.gridH[ci]:
      for bx in 0 ..< e.gridW[ci]:
        var t: array[64, float]
        for y in 0 .. 7:
          for u in 0 .. 7:
            var s = 0.0
            for x in 0 .. 7:
              s += (float(plane[(by * 8 + y) * pw + bx * 8 + x]) - 128.0) * cm[u][x]
            t[y * 8 + u] = nudged(s, sp.nudge)
        let base = (by * e.gridW[ci] + bx) * 64
        for v in 0 .. 7:
          for u in 0 .. 7:
            var s = 0.0
            for y in 0 .. 7:
              s += t[y * 8 + u] * cm[v][y]
            let nat = v * 8 + u
            var k = 0
            while Zig[k] != nat:
              inc k
            e.coefs[ci][base + k] = quantised(nudged(s, sp.nudge), q[][nat])

# ------------------------------------------------------------------ stream

proc writeTables(e: var Enc, slots: openArray[int]) =
  for slot in slots:
    var body = @[byte(((if slot < 4: 0 else: 1) shl 4) or (slot and 3))]
    for l in 1 .. 16:
      body.add byte(e.tabs[slot].bits[l])
    body.add e.tabs[slot].vals
    e.putSeg(0xC4, body)

proc writeScan(e: var Enc, sc: Scan) =
  let seq0 = e.spec.script == skSequential
  e.counting = true
  for s in 0 .. 7:
    e.freq[s] = default(array[257, int])
  e.codeScan(sc)
  e.counting = false
  var used: seq[int]
  for s in 0 .. 7:
    var any = false
    for x in 0 .. 255:
      any = any or e.freq[s][x] > 0
    if any:
      e.tabs[s] = genTable(e.freq[s])
      used.add s
  e.writeTables(used)
  var body = @[byte(sc.comps.len)]
  for ci in sc.comps:
    let dcs = if seq0 and ci > 0: 1 else: 0
    body.add byte(ci + 1)
    body.add byte((dcs shl 4) or dcs)
  body.add byte(sc.ss)
  body.add byte(sc.se)
  body.add byte((sc.ah shl 4) or sc.al)
  e.putSeg(0xDA, body)
  e.codeScan(sc)

proc encodeJpeg*(spec: JpegSpec, pix: openArray[byte]): seq[byte] =
  ## The stream for `pix`, `spec.comps` samples a pixel.
  doAssert spec.comps in 1 .. 3 and pix.len >= spec.width * spec.height * spec.comps
  var e = Enc(spec: spec)
  for ci in 0 ..< spec.comps:
    e.hmax = max(e.hmax, spec.h[ci])
    e.vmax = max(e.vmax, spec.v[ci])
  for ci in 0 ..< spec.comps:
    doAssert e.hmax mod spec.h[ci] == 0 and e.vmax mod spec.v[ci] == 0
  e.mcusX = ceilDiv(spec.width, 8 * e.hmax)
  e.mcusY = ceilDiv(spec.height, 8 * e.vmax)
  for ci in 0 ..< spec.comps:
    e.gridW[ci] = e.mcusX * spec.h[ci]
    e.gridH[ci] = e.mcusY * spec.v[ci]
    e.bw[ci] = ceilDiv(ceilDiv(spec.width * spec.h[ci], e.hmax), 8)
    e.bh[ci] = ceilDiv(ceilDiv(spec.height * spec.v[ci], e.vmax), 8)
  e.transform(pix)
  e.buf = @[0xFF'u8, 0xD8]
  for t in 0 ..< (if spec.comps == 1: 1 else: 2):
    var body = @[byte(t)]
    for k in 0 .. 63:
      body.add byte(e.quant[t][Zig[k]])
    e.putSeg(0xDB, body)
  var sof = @[
    8'u8,
    byte(spec.height shr 8),
    byte(spec.height and 255),
    byte(spec.width shr 8),
    byte(spec.width and 255),
    byte(spec.comps),
  ]
  for ci in 0 ..< spec.comps:
    sof.add byte(ci + 1)
    sof.add byte((spec.h[ci] shl 4) or spec.v[ci])
    sof.add byte(if ci == 0: 0 else: 1)
  e.putSeg(if spec.script == skSequential: 0xC0 else: 0xC2, sof)
  if spec.restart > 0:
    e.putSeg(0xDD, [byte(spec.restart shr 8), byte(spec.restart and 255)])
  var all: seq[int]
  for ci in 0 ..< spec.comps:
    all.add ci
  case spec.script
  of skSequential:
    e.writeScan(Scan(comps: all, ss: 0, se: 63))
  of skProgressivePlain:
    e.writeScan(Scan(comps: all, ss: 0, se: 0))
    for ci in all:
      e.writeScan(Scan(comps: @[ci], ss: 1, se: 63))
  of skProgressive:
    e.writeScan(Scan(comps: all, ss: 0, se: 0, ah: 0, al: 1))
    for ci in all:
      e.writeScan(Scan(comps: @[ci], ss: 1, se: 63, ah: 0, al: 1))
    e.writeScan(Scan(comps: all, ss: 0, se: 0, ah: 1, al: 0))
    for ci in all:
      e.writeScan(Scan(comps: @[ci], ss: 1, se: 63, ah: 1, al: 0))
  e.buf.add 0xFF
  e.buf.add 0xD9
  result = e.buf
