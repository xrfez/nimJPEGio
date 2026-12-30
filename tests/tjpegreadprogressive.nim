## Runs alone: timed scan-limit refusals fail if the machine is busy.
## Every rule of the scan script broken
## in one scan of a valid stream (refinement before first, overlapping bands, a bit
## skipped, Ah/Al not following, Se below Ss, a DC scan with Se 5, an AC scan of two
## components, a repeated scan) is refused with the picture of the earlier scans kept;
## the scan limit (500 repeats, legal streams of 128 and 896 scans; 100 at the default); the picture after each scan;
## cuts at 40 places of every progressive fixture, decoded fresh, after the same picture
## and after another progressive picture (bit-identical); a one-block picture cut at every
## byte of every scan (the half-read block is not kept); a restart marker out of order;
## every byte of four streams changed; 100 tiles through one decoder without allocating;
## the limits.
## Progressive, later: the restore of the half-read block made unconditional cannot be
## seen to fail (a block inside an end-of-band run reads no bits, so it never fails: the
## guard is defensive); with no restore, or no copy for refinement blocks inside a run, the
## one-block cut test fails; the end-of-image requirement, the DC requirement, the flag and
## the `maxScans` option each broken fail their tests. Removing the scan limit lets
## the 101st scan through at the default of 100; a default of 500 fails its assertion.
## A limit capped at 100 fails the 128-scan assertion; scan 101 decoded and then refused
## fails the swapped-scan assertion (its picture must stay that of 100 scans). A limit capped
## at 100 in the timing test fails its count of 500 scans.
## Progressive, the same way: the clearing of the coefficient store taken out (a cut
## stream depended on the old picture); the correction bits of the nonzero coefficients not
## counted as passed ("jsDamaged" on a valid stream); the restoring of the half-read block
## taken out (the one-block cut kept part of the scan); the scan limit taken out (128 scans
## decoded); the check that a first scan was not sent before, the check that a refinement
## follows the bit above, the Se = 0 rule of DC scans, the one-component rule of AC scans,
## the Al = Ah - 1 rule, the Ah and Al limit and the Se limit, each taken out (the refusal
## of its case became jsDamaged or jsOk); the extra bits of an end-of-band run left out.
## The scan header's component count and length checks: without the check for a count of 0
## the DC scan of no component was accepted and a picture written; without the one for an
## empty header the count was read past the end of the data (an IndexDefect).
## Damaged scans: with a failed MCU skipped alone, and not with all its interval, 500
## damaged scans took some 60 times as long as one ("500 scans").
## Dequantising a block: without the upper limit, without the lower one, with the products
## moved in zigzag order or the last eight not moved, a coefficient differed ("stored");
## with the test of the AC coefficients starting at place 2 or ending before place 63 a
## block with one AC coefficient passed for flat ("lone AC"). Without the check of the
## length under `-d:jpegChecked` a store of 65 places was accepted.
## Run it also with `-d:jpegChecked`, which turns the compiler's overflow and bounds
## checks back on in the procs that otherwise run without them, and with `-d:danger`
## and `-d:release`: `nim c -r [-d:jpegChecked|-d:release|-d:danger] tests/tjpegreadprogressive.nim`.

import std/[importutils, os, sequtils, times]
import nimJPEGio
import nimJPEGio/[decoderstate, tables]
import nimJPEGio/progressive {.all.}
import utils/jpegread

privateAccess(JpegDecoder)

proc meanDiff(a, b: openArray[byte]): float =
  var t = 0
  for i in 0 ..< a.len:
    t += abs(int(a[i]) - int(b[i]))
  result = t / a.len

proc checkDequant(store: array[64, int16], steps: array[64, uint16], what: string) =
  ## Compares one block with exact products, limited and moved one at a time.
  var coef: array[64, int32]
  for c in coef.mitems:
    c = low(int32) # no result: shows a place that is not written
  let flat = dequantBlock(store, steps, coef)
  for k, i in Zigzag:
    let expected = clamp(int64(store[k]) * int64(steps[k]), -65536, 65536)
    doAssert int64(coef[i]) == expected,
      what & ": stored " & $store[k] & " step " & $steps[k] & " at " & $k & ": " &
        $coef[i]
  doAssert flat == store[1 .. 63].allIt(it == 0), what & ": flat is " & $flat

proc dequantisedExtremes() =
  # Every pair visits every place of the block. The products 65535, 65536 and 65538 of
  # both signs stand on either side of the limit; -32768 * 65535 is the largest.
  const
    Stored16 = [-32768'i16, -32767, -257, -2, -1, 0, 1, 2, 257, 32767]
    Steps = [1'u16, 2, 255, 256, 32767, 32768, 32769, 65535]
    Pairs = Stored16.len * Steps.len
  for shift in 0 ..< Pairs:
    var
      store: array[64, int16]
      steps: array[64, uint16]
    for k in 0 ..< 64:
      let pair = (k + shift) mod Pairs
      store[k] = Stored16[pair mod Stored16.len]
      steps[k] = Steps[pair div Stored16.len]
    checkDequant(store, steps, "mixed")

proc dequantisedLoneAc() =
  var steps: array[64, uint16]
  for k in 0 ..< 64:
    steps[k] = uint16(k + 1)
  for dc in [0'i16, 1, -32768]:
    var store: array[64, int16]
    store[0] = dc
    checkDequant(store, steps, "DC alone")
    for k in 1 .. 63:
      for value in [1'i16, -1, 256, 32767, -32768]:
        store[k] = value
        checkDequant(store, steps, "lone AC at " & $k)
      store[k] = 0

proc progressiveScanHeaders(
    d: seq[byte], refused: proc(bad: seq[byte], at: int, what: string)
) =
  let sp = scanSpans(d)
  let size = 17 * 33 * 3
  # an AC scan of two components; a component that is not in the frame; a repeated one
  var two = scanBody(d, 1)
  two = @[2'u8, 1, 0x00, 2, 0x11] & two[^3 ..< two.len]
  refused(replaceScanHeader(d, 1, two), 1, "an AC scan of two components")
  refused(replaceScanHeader(d, 1, @[1'u8, 9, 0x00, 1, 5, 0x02]), 1, "unknown component")
  refused(
    replaceScanHeader(d, 0, @[3'u8, 1, 0, 1, 0, 3, 0, 0, 0, 0x01]),
    0,
    "repeated component",
  )
  # a scan header of the wrong length, and zero components
  refused(replaceScanHeader(d, 1, @[1'u8, 1, 0, 1, 5]), 1, "short header")
  refused(replaceScanHeader(d, 1, @[0'u8, 1, 5, 0x02]), 1, "no component")
  refused(replaceScanHeader(d, 0, @[0'u8, 0, 0, 0x01]), 0, "no component, DC")
  refused(
    d[0 ..< sp[0].start] & @[0xFF'u8, 0xDA, 0, 2],
    0,
    "empty header at the end of the data",
  )
  # an AC scan before the DC scan decodes (the blocks are not decoded without their DC)
  # a Huffman table that the scan needs and the stream never defined
  let (tabs, img) = splitTables(d)
  doAssert decode(img, Stored, size)[0].status == jsMissingTable
  var t = JpegTables()
  doAssert readJpegTables(tabs, t) == jsOk
  let (rt, bt) = decode(img, Stored, size, t, true)
  doAssert rt.ok, $rt.status
  doAssert bt == decode(d, Stored, size)[1]

proc progressiveScanScriptRules() =
  # Each rule of a progressive script, broken in one scan of a valid stream: the scan is
  # refused (`jsBadScan`), what the scans before it gave is decoded as it would be
  # without the rest, and nothing after it is read.
  let d = fixture("enc_prog_default_444_17x33")
  let sp = scanSpans(d)
  doAssert sp.len == 10
  let size = 17 * 33 * 3
  proc refused(bad: seq[byte], at: int, what: string) =
    let (r, b) = decode(bad, Stored, size)
    doAssert r.status == jsBadScan, what & ": " & $r.status
    if at == 0:
      doAssert r.written == 0, what
    else:
      let (r2, b2) = decode(upToScan(d, at), Stored, size)
      doAssert r2.status == jsOk and b == b2, what & ": picture before the bad scan"

  proc withTail(n: int, ss, se, ahal: byte): seq[byte] =
    var body = scanBody(d, n)
    body[^3] = ss
    body[^2] = se
    body[^1] = ahal
    replaceScanHeader(d, n, body)

  # scan 0: DC, all components, Al 1. scan 1: Y AC 1..5 Al 2. scan 5: Y 1..63 Ah 2 Al 1
  refused(withTail(0, 0, 0, 0x10), 0, "refinement before the first scan")
  refused(withTail(0, 0, 0, 0x21), 0, "Ah 2 after nothing")
  refused(withTail(0, 0, 0, 0x0E), 0, "Al 14")
  refused(withTail(0, 0, 0, 0xE0), 0, "Ah 14")
  refused(withTail(0, 0, 5, 0x01), 0, "DC scan with Se 5")
  refused(withTail(1, 1, 0, 0x02), 1, "Se below Ss")
  refused(withTail(1, 1, 64, 0x02), 1, "Se 64")
  refused(withTail(1, 64, 64, 0x02), 1, "Ss 64")
  refused(withTail(4, 3, 63, 0x02), 4, "overlapping bands (3..5 sent in scan 1)")
  refused(withTail(5, 1, 63, 0x20), 5, "Ah 2 with Al 0")
  refused(withTail(5, 1, 63, 0x10), 5, "Ah 1 while the bit sent was 2")
  refused(withTail(5, 1, 63, 0x32), 5, "Ah 3 with Al 2")
  refused(withTail(5, 1, 63, 0x01), 5, "a refinement that is a first scan again")
  # the same scan twice
  var dup = d[0 ..< sp[1].stop]
  dup.add d[sp[0].start ..< sp[1].stop]
  dup.add d[sp[1].stop ..< d.len]
  let (rd, _) = decode(dup, Stored, size)
  doAssert rd.status == jsBadScan
  progressiveScanHeaders(d, refused)

proc progressiveScanBounds() =
  # a scan sent again (500 times) and a legal script of 128 scans: both end at the rule
  let d = fixture("enc_prog_default_444_17x33")
  let sp = scanSpans(d)
  var rep = d[0 ..< sp[1].stop]
  for i in 0 ..< 500:
    rep.add d[sp[1].start ..< sp[1].stop]
  rep.add [0xFF'u8, 0xD9]
  let t0 = epochTime()
  let (r, _) = decode(rep, Stored, 17 * 33 * 3)
  doAssert r.status == jsBadScan and r.written > 0, $r.status
  doAssert epochTime() - t0 < 0.5
  doAssert MaxProgressiveScans == 100 and JpegOptions().maxScans == 100
  let many = readBytes(Dir / "enc_prog_many_scans_8x8.jpg")
  doAssert scanSpans(many).len == 128
  # raised, the 128 scans are legal and complete
  let (rm, bm) = decode(many, JpegOptions(output: joStored, maxScans: 128), 64)
  doAssert rm.ok and not rm.info.incomplete
  # exactly 128 scans are accepted: a limit of 127 refuses the last one
  doAssert decode(many, JpegOptions(output: joStored, maxScans: 127), 64)[0].status ==
    jsBadScan
  # at the default: scan 100 is accepted, 101 refused; the picture is that of 100 scans
  let (rl, bl) = decode(many, Stored, 64)
  doAssert rl.status == jsBadScan and rl.written == 64
  let (r100, b100) = decode(upToScan(many, 100), Stored, 64)
  doAssert r100.ok and r100.info.incomplete and b100 == bl
  let (r101, b101) = decode(upToScan(many, 101), Stored, 64)
  doAssert r101.status == jsBadScan and b101 == bl
  let more = JpegOptions(output: joStored, maxScans: 101)
  let (rmore, _) = decode(upToScan(many, 101), more, 64)
  doAssert rmore.ok and rmore.info.incomplete
  # scan 101 must not change the pixels before it is refused. Scans 99 and 101 refine
  # different coefficients, so swapping them keeps the stream legal, and then the 101st
  # scan does change the picture
  let manySpans = scanSpans(many)
  let swapped =
    many[0 ..< manySpans[98].start] & many[manySpans[100].start ..< manySpans[100].stop] &
    many[manySpans[99].start ..< manySpans[100].start] &
    many[manySpans[98].start ..< manySpans[98].stop] &
    many[manySpans[100].stop ..< many.len]
  let (s100, sb100) = decode(upToScan(swapped, 100), Stored, 64)
  doAssert s100.ok and s100.info.incomplete
  let (s101, sb101) = decode(swapped, Stored, 64)
  doAssert s101.status == jsBadScan and sb101 == sb100
  let (s101more, sbmore) = decode(upToScan(swapped, 101), more, 64)
  doAssert s101more.ok and sbmore != sb100
  # the same limit for a picture read by rows and at a reduced scale
  proc byRows(data: seq[byte], opts: JpegOptions): JpegStatus =
    var
      rows: JpegRows
      pixels: array[64, byte]
    doAssert rows.startRows(data, opts).ok
    rows.nextRows(data, pixels).status

  doAssert byRows(upToScan(many, 101), JpegOptions(output: joStored)) == jsBadScan
  doAssert byRows(upToScan(many, 101), more) == jsOk
  let eighth = JpegOptions(scale: jscEighth)
  doAssert decodeJpeg(upToScan(many, 101), eighth).status == jsBadScan
  doAssert decodeJpeg(upToScan(many, 100), eighth).ok
  doAssert decode(many, JpegOptions(output: joStored, maxScans: 0), 64)[0].status ==
    jsBadScan
  # a legal stream of 896 scans (every bit of every coefficient apart): 100 at the default
  let deep = readBytes(Dir / "enc_prog_deep_scans_8x8.jpg")
  doAssert scanSpans(deep).len == 896
  let t1 = epochTime()
  let (rd, _) = decode(deep, Stored, 64)
  doAssert rd.status == jsBadScan and rd.written == 64 and epochTime() - t1 < 0.5
  # raised, the whole stream decodes, completely
  let (rall, _) = decode(deep, JpegOptions(output: joStored, maxScans: 900), 64)
  doAssert rall.ok and not rall.info.incomplete

proc progressivePictureGrowsScanByScan() =
  # cut after each scan: the picture is complete from the DC scan on (ok, flagged incomplete
  # until the last scan) and the error against the final picture does not grow
  for name in [
    "progressive_64x48", "enc_prog_default_420_35x19", "enc_prog_deep3_444_24x16"
  ]:
    let d = fixture(name)
    let pk = peekJpeg(d)
    let size = outputSize(pk.info, Stored)
    let (full, fb) = decode(d, Stored, size)
    doAssert full.ok
    let n = scanSpans(d).len
    var last = 1.0e9
    var dcDone = 0
    for k in 1 .. n:
      let (r, b) = decode(upToScan(d, k), Stored, size)
      doAssert r.ok and r.info.incomplete == (k < n), name
      if k == n:
        doAssert b == fb, name
      if r.mcus == r.mcusTotal:
        inc dcDone
        let e = meanDiff(b, fb)
        doAssert e <= last + 0.5,
          name & ": scan " & $k & " is worse than the one before"
        last = e
    doAssert dcDone >= n - 1, name

proc progressiveCutStreams() =
  # a progressive stream cut anywhere: the whole picture area is written; a fresh decoder, one
  # that held a noisy progressive picture and one that held the same picture give the same bytes
  var cases = 0
  var dirtyNoise: JpegDecoder
  var mem = newSeq[byte](64 * 48 * 3)
  doAssert decodeJpeg(dirtyNoise, fixture("progressive_64x48"), mem, Stored).ok
  for f in fixtures():
    if isProgressive(f.name):
      let d = fixture(f.name)
      let o = JpegOptions(output: joStored, fill: 0x55)
      let size = f.w * f.h * f.comps
      var dirtySame: JpegDecoder
      var tmp = newSeq[byte](size)
      doAssert decodeJpeg(dirtySame, d, tmp, o).ok
      let first = scanSpans(d)[0].start + 6
      let last = d.len - 3
      for k in 0 ..< 40:
        let cut = first + (last - first) * k div 39
        let (r0, b0) = decode(d.toOpenArray(0, cut - 1), o, size)
        doAssert r0.status in {jsTruncated, jsDamaged, jsNoScan, jsMissingTable},
          $r0.status
        var b1 = newSeq[byte](size)
        var b2 = newSeq[byte](size)
        let r1 = decodeJpeg(dirtySame, d.toOpenArray(0, cut - 1), b1, o)
        let r2 = decodeJpeg(dirtyNoise, d.toOpenArray(0, cut - 1), b2, o)
        doAssert r0.status == r1.status and r0.status == r2.status and r0.mcus == r1.mcus and
          r0.mcus == r2.mcus
        doAssert b1 == b0, f.name & ": cut " & $cut & " depends on the old coefficients"
        doAssert b2 == b0,
          f.name & ": cut " & $cut & " depends on another picture's coefficients"
        inc cases
  doAssert cases > 1500

proc progressiveCutBlockKeepsEarlierScans() =
  # a one-block picture cut inside the data of any scan, at any byte: the block is as the
  # scans before that one left it (the half-decoded block is not kept)
  let d = fixture("enc_prog_grey_8x8")
  let sp = scanSpans(d)
  doAssert sp.len == 6
  for n in 1 ..< sp.len:
    let (_, before) = decode(upToScan(d, n), Stored, 64)
    var cuts = 0
    for cut in sp[n].hdrEnd ..< sp[n].stop:
      var c = d[0 ..< cut]
      c.add [0xFF'u8, 0xD9]
      let (r, b) = decode(c, Stored, 64)
      doAssert r.status == jsTruncated, $r.status
      doAssert b == before, "scan " & $n & " cut at " & $cut
      inc cuts
    doAssert cuts > 0 or n == 5 # DC refinement: a bit or none

proc progressiveIncompleteScripts() =
  let d = fixture("enc_prog_default_420_35x19")
  let sp = scanSpans(d)
  let size = 35 * 19 * 3
  # complete: ok, not flagged
  let (rf, _) = decode(d, Stored, size)
  doAssert rf.ok and not rf.info.incomplete
  # whole scans then the end of image, the DC sent: ok, flagged
  for k in 1 ..< sp.len:
    let (r, _) = decode(upToScan(d, k), Stored, size)
    doAssert r.ok and r.info.incomplete and r.mcus == r.mcusTotal, $k
  # a script that never sends the high bands at all (DC scan then end)
  doAssert decode(upToScan(d, 1), Stored, size)[0].ok
  # cut inside a scan, with or without an end of image after it: truncated
  for k in 1 ..< sp.len:
    let mid = (sp[k].hdrEnd + sp[k].stop) div 2
    doAssert decode(d[0 ..< mid], Stored, size)[0].status == jsTruncated, $k
    doAssert decode(d[0 ..< mid] & @[0xFF'u8, 0xD9], Stored, size)[0].status ==
      jsTruncated, $k
  # whole scans but no end of image: truncated
  for k in 1 ..< sp.len:
    let (r, _) = decode(d[0 ..< sp[k - 1].stop], Stored, size)
    doAssert r.status == jsTruncated and r.info.incomplete, $k
  # the end of image after the DC scan of only some components: the rest has no DC
  let nonint = fixture("enc_prog_nosa_420_35x19")
  let sn = scanSpans(nonint)
  doAssert sn[0].stop > 0
  # scans of one component only (the DC scan comes first for all, so drop it)
  var noDc = nonint[0 ..< sn[0].start]
  noDc.add nonint[sn[0].stop ..< sn[^1].stop]
  noDc.add [0xFF'u8, 0xD9]
  let (rn, _) = decode(noDc, Stored, size)
  doAssert rn.status == jsTruncated and rn.mcus == 0, $rn.status
  # a peek never says incomplete
  doAssert not peekJpeg(d).info.incomplete

proc progressiveCutBlocksAreWhole() =
  # a grey picture cut at every byte of every scan: each 8x8 block is either as the scans
  # before this one left it or as this scan leaves it, and the blocks that are finished
  # come first (a block that the cut falls inside is not kept half done; a block inside an
  # end-of-band run is not disturbed)
  for name in [
    "enc_prog_bands_grey_96x40", "enc_prog_bands_rst_grey_96x40",
    "enc_prog_grey_h2v2_20x20",
  ]:
    let d = fixture(name)
    let pk = peekJpeg(d).info
    let w = pk.width
    let h = pk.height
    let sp = scanSpans(d)
    for n in 1 ..< sp.len:
      let (ra, a) = decode(upToScan(d, n), Stored, w * h)
      let (rb, b) = decode(upToScan(d, n + 1), Stored, w * h)
      doAssert ra.ok and rb.ok
      for cut in sp[n].hdrEnd ..< sp[n].stop:
        let (r, p) = decode(d[0 ..< cut] & @[0xFF'u8, 0xD9], Stored, w * h)
        doAssert r.status == jsTruncated or r.ok, $r.status
        var seenOld = false
        for by in 0 ..< (h + 7) div 8:
          for bx in 0 ..< (w + 7) div 8:
            var eqA = true
            var eqB = true
            for y in by * 8 ..< min(h, by * 8 + 8):
              for x in bx * 8 ..< min(w, bx * 8 + 8):
                eqA = eqA and p[y * w + x] == a[y * w + x]
                eqB = eqB and p[y * w + x] == b[y * w + x]
            doAssert eqA or eqB,
              name & ": scan " & $n & " cut " & $cut & " block " & $(bx, by)
            if eqA and not eqB:
              seenOld = true
            elif eqB and not eqA:
              doAssert not seenOld,
                name & ": scan " & $n & " cut " & $cut & " block " & $(bx, by)

proc progressiveRestartOutOfOrder() =
  let d = fixture("enc_prog_rst_nosa_420_32x24")
  var p = scanSpans(d)[1].hdrEnd
  var seen = false
  while p + 1 < d.len and not seen:
    if d[p] == 0xFF and d[p + 1] >= 0xD0 and d[p + 1] <= 0xD7:
      seen = true
    else:
      inc p
  doAssert seen
  var bad = d
  bad[p + 1] = 0xD0 + ((d[p + 1] - 0xD0 + 3) and 7)
  let (r, _) = decode(bad, Stored, 32 * 24 * 3)
  doAssert r.status == jsDamaged and r.written > 0, $r.status

proc progressiveHostileBytes() =
  # every byte of small progressive streams set to a few other values, and spliced: no
  # exception, nothing written outside the buffer (`decode` checks the guard)
  var rnd = Lcg(s: 77)
  var decoded = 0
  for (name, size) in [
    ("progressive_grey_7x5", 35),
    ("enc_prog_420_5x7", 105),
    ("enc_prog_bands_grey_96x40", 96 * 40),
    ("enc_prog_default_444_17x33", 17 * 33 * 3),
  ]:
    let d = fixture(name)
    let step = max(1, d.len div 700)
    for i in countup(0, d.len - 1, step):
      for v in [0'u8, 0xFF, d[i] xor 0x55, byte(rnd.next() and 255)]:
        var m = d
        m[i] = v
        discard decode(m, Stored, size)
        inc decoded
    for i in 0 ..< 150:
      var m = d
      let a = rnd.next() mod d.len
      let b = rnd.next() mod d.len
      for j in 0 ..< 8:
        if a + j < m.len:
          m[a + j] = d[(b + j) mod d.len]
      discard decode(m, Stored, size)
      inc decoded
  doAssert decoded > 3000

proc progressiveDecoderReuse() =
  # 100 progressive tiles through one decoder: no allocation after the first, the same bytes
  # as a fresh decoder, also after a sequential picture and after a larger progressive one
  let names = [
    "progressive_64x48", "progressive_420_64x48_rst2", "progressive_grey_64x48",
    "progressive_grey_64x48_rst3", "ycc420_64x48_q75",
  ]
  var dec: JpegDecoder
  var mem = newSeq[byte](64 * 48 * 4)
  template allocs(): int =
    cast[tuple[allocs, deallocs: int]](getAllocStats()).allocs

  var data: seq[seq[byte]]
  for nm in names:
    data.add fixture(nm)
    doAssert decodeJpeg(dec, data[^1], mem, JpegOptions(output: joRgba)).ok
  let before = allocs()
  for i in 0 ..< 100:
    doAssert decodeJpeg(dec, data[i mod names.len], mem, JpegOptions(output: joRgba)).ok
  doAssert allocs() - before == 0, "allocations: " & $(allocs() - before)
  for (nm, dt) in zip(names, data):
    var a = newSeq[byte](64 * 48 * 4)
    var b = newSeq[byte](64 * 48 * 4)
    doAssert decodeJpeg(dec, dt, a, JpegOptions(output: joRgba)).ok
    doAssert decodeJpeg(dt, b, JpegOptions(output: joRgba)).ok
    doAssert a == b, nm

proc progressiveLimits() =
  # the coefficient store is counted like the planes: a claim above the sample limit is
  # refused at the frame header, and a claim within it allocates nothing unless the caller
  # offers a buffer for the whole picture
  var big = fixture("progressive_grey_64x48")
  let sof = sofAt(big)
  big[sof + 5] = 0x20 # 8192 x 8192 grey
  big[sof + 6] = 0
  big[sof + 7] = 0x20
  big[sof + 8] = 0
  doAssert peekJpeg(big, Stored).status == jsOk and
    peekJpeg(big, Stored).info.progressive
  doAssert decode(big, JpegOptions(output: joStored, maxSamples: 1 shl 20), 100)[0].status ==
    jsTooLarge
  let m0 = getTotalMem()
  doAssert decode(big, Stored, 100)[0].status == jsBufferSize
  doAssert getTotalMem() - m0 < 1 shl 20
  # 20000 x 20000: above the default limit
  for i in [5, 7]:
    big[sof + i] = 0x4E
    big[sof + i + 1] = 0x20
  doAssert decode(big, Stored, 100)[0].status == jsTooLarge
  # the same claim in a small stream, decoded into a buffer that fits: the work is the
  # picture's (here 8192 x 8192 grey), not the stream's; it ends truncated
  var claim = fixture("progressive_grey_64x48")
  claim[sof + 5] = 0x04 # 1024 x 1024
  claim[sof + 6] = 0
  claim[sof + 7] = 0x04
  claim[sof + 8] = 0
  let t0 = epochTime()
  let (rc, _) = decode(claim, Stored, 1024 * 1024)
  doAssert rc.status in {jsTruncated, jsDamaged} and epochTime() - t0 < 1.0, $rc.status

proc progressiveDamagedScansTime() =
  # 500 scans without data over 65,536 blocks: a damaged scan ends at once, so the
  # decode costs one picture and not 500 passes over it
  let deep = fixture("enc_prog_deep_scans_8x8")
  let spans = scanSpans(deep)
  var stream = deep[0 ..< spans[0].start]
  let sof = sofAt(stream)
  for i in [5, 7]: # 2048 x 2048
    stream[sof + i] = 8
    stream[sof + i + 1] = 0
  var head = stream
  for n in 0 ..< 500:
    if n > 0:
      stream.add deep[spans[n - 1].stop ..< spans[n].start]
    stream.add deep[spans[n].start ..< spans[n].hdrEnd]
  var pixels = newSeq[byte](2048 * 2048)
  var dec: JpegDecoder
  let all500 = JpegOptions(output: joStored, maxScans: 500)

  proc seconds(data: openArray[byte]): float =
    ## The shortest of three decodes, each with the limit of 500 scans.
    result = Inf
    for _ in 0 ..< 3:
      let t0 = epochTime()
      let r = decodeJpeg(dec, data, pixels, all500)
      result = min(result, epochTime() - t0)
      doAssert r.written == pixels.len and r.mcus == 0, $r.status

  let first = deep[spans[0].start ..< spans[0].hdrEnd]
  let one = seconds(head & first & marker(0xD9))
  let all = seconds(stream & marker(0xD9))
  doAssert dec.scans == 500, "scans " & $dec.scans
  doAssert all < 10 * one + 0.2, "500 scans " & $all & " s, one " & $one & " s"

when defined(jpegChecked) and compileOption("assertions"):
  proc dequantisedLength() =
    var
      steps: array[64, uint16]
      coef: array[64, int32]
    for length in [65, 63]:
      doAssertRaises AssertionDefect:
        discard dequantBlock(newSeq[int16](length), steps, coef)

proc main*() =
  ## Runs the progressive scan-rule, cut, restart and limit checks.
  dequantisedExtremes()

  dequantisedLoneAc()

  when defined(jpegChecked) and compileOption("assertions"):
    dequantisedLength()

  # ---------------------------------------------------------------- progressive

  progressiveScanScriptRules()

  progressiveScanBounds()

  progressivePictureGrowsScanByScan()

  progressiveCutStreams()

  progressiveCutBlockKeepsEarlierScans()

  progressiveIncompleteScripts()

  progressiveCutBlocksAreWhole()

  progressiveRestartOutOfOrder()

  progressiveHostileBytes()

  progressiveDecoderReuse()

  progressiveLimits()

  progressiveDamagedScansTime()

  echo "tjpegreadprogressive: ok"

when isMainModule:
  main()
