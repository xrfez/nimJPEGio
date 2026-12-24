## Runs alone: timed refusals of a huge frame and of a repeated scan fail if the machine is busy.
## Streams cut at every byte, every single-byte change of small files, random
## splices, restart markers out of order, a partial picture
## whose decoded MCUs equal the full decode and whose rest is the fill value.
## Seen to fail (each by breaking the decoder, running this file, restoring it): the
## restart check accepting any restart marker ("restart out of order" returned
## jsOk); the check for reading past the data removed (a cut stream returned
## jsOk); the guarded upsampling taken out (good MCUs next to cut ones differ);
## the check for a scanned component taken out (500 rescans were decoded, 0.8 s);
## the all-ones check of a Huffman table taken out; the output sample limit taken out;
## in `readCoefBlock`, the limit of the DC, of an AC value from the short table or of one
## read the long way taken out, each alone ("coefficient not limited").
## Under AddressSanitizer, assigning `(r, _) = decodeFull(...)` in the restart
## tests leaked the returned buffers on Nim 2.4.2. Access the result field directly.
## Run it also with `-d:jpegChecked`, which turns the compiler's overflow and bounds
## checks back on in the procs that otherwise run without them, and with `-d:danger`
## and `-d:release`: `nim c -r [-d:jpegChecked|-d:release|-d:danger] tests/tjpegreadhostile.nim`.

import std/[bitops, importutils, strutils, times]
import nimJPEGio
import nimJPEGio/[bitreader, bitwriter, blocks]
from nimJPEGio/tables import parseDht
from nimJPEGio/types import Huff
import utils/jpegread

privateAccess(JpegTables)

const
  EndCode = 0b10'u32
    ## The code of symbol 0 in `twoCodes`, one bit longer than the first.
  CoefLimit = 1 shl 16 ## The largest magnitude `readCoefBlock` returns.

proc twoCodes(length, size: int): Huff =
  ## A table of two codes: `length` zero bits for a value of `size` bits with no zero
  ## run, then `EndCode` for symbol 0 (no DC difference, or the end of the block).
  var body = newSeq[byte](17)
  body[length] = 1
  body[length + 1] = 1
  body.add [byte(size), 0]
  var tabs = JpegTables()
  doAssert parseDht(tabs, body, 0, body.len) == jsOk
  result = tabs.dc[0]

proc readOneCoef(value, step, length, at: int, pred = 0'i64): int =
  ## Codes a block whose only coefficient is `value`, at zigzag index `at` (0 or 1),
  ## with a code of `length` bits, and returns what `readCoefBlock` makes of it.
  let size = fastLog2(abs(value)) + 1
  let table = twoCodes(length, size)
  # the short table holds a code and its value bits when they fit in 9 bits together
  doAssert (table.fastAc[0] != 0) == (length + size <= 9)
  var data: seq[byte]
  var w = initBitWriter(data)
  w.reserveBlock(data)
  if at == 1:
    w.putBits(data, EndCode, length + 1)
  w.putBits(data, 0, length)
  let extended =
    if value < 0:
      value + (1 shl size) - 1
    else:
      value
  w.putBits(data, uint32(extended), size)
  w.putBits(data, EndCode, length + 1)
  w.finish(data)
  var
    r = BitReader()
    q: array[64, uint16]
    coef: array[64, int32]
    dcPred = pred
  q[at] = uint16(step)
  doAssert readCoefBlock(r, data, table, table, q, dcPred, coef) == at
  result = coef[at]

proc checkCoefLimit(length, at: int, products: openArray[(int, int)]) =
  ## Each product of a value and a quantiser step, with either sign, is kept up to
  ## `CoefLimit` and limited beyond it.
  for (value, step) in products:
    for v in [value, -value]:
      doAssert readOneCoef(v, step, length, at) == clamp(
        v * step, -CoefLimit, CoefLimit
      ), "coefficient not limited: " & $(v, step, length, at)

proc checkCoefLimits() =
  ## Values at, next to and far beyond the limit, for the DC and both ways an AC is read.
  # 65535, 65536, 65538 (65537 is prime) and the largest value of 8 bits
  const near = [(255, 257), (128, 512), (6, 10923), (255, 65535)]
  const largest = [(32767, 65535)] # 15 bits: never in the short table
  checkCoefLimit(length = 1, at = 0, near)
  checkCoefLimit(length = 1, at = 0, largest)
  checkCoefLimit(length = 1, at = 1, near) # the short table
  checkCoefLimit(length = 10, at = 1, near) # the long way
  checkCoefLimit(length = 10, at = 1, largest)
  # a predictor at the bound that the unchecked arithmetic relies on
  for sign in [-1, 1]:
    let pred = int64(sign) shl 42 - sign * 32768
    doAssert readOneCoef(sign * 32767, 65535, 1, 0, pred) == sign * CoefLimit,
      "coefficient not limited: predictor " & $pred

proc main*() =
  ## Runs the cut, damage, restart, limit and table checks.
  # ---------------------------------------------------------------- damage and partial pictures

  block partial_picture:
    # 4:4:4, 8 x 6 MCUs: the MCUs before a cut equal the full decode, the rest is the fill
    let d = fixture("ycc444_64x48_q75")
    let (full, fb) = decodeFull(d, Stored)
    doAssert full.ok
    var seenPartial = 0
    for fill in [byte(0), 0x55]:
      for cut in countup(sosAt(d) + 20, d.len - 3, 37):
        let (r, buf) = decodeFull(
          d.toOpenArray(0, cut - 1), JpegOptions(output: joStored, fill: fill)
        )
        doAssert r.status == jsTruncated, $cut & ": " & $r.status
        doAssert r.written == 64 * 48 * 3 and r.mcusTotal == 48
        if r.mcus > 0 and r.mcus < 48:
          inc seenPartial
        for m in 0 ..< 48:
          let mx = m mod 8
          let my = m div 8
          for y in 0 ..< 8:
            for x in 0 ..< 8:
              for c in 0 ..< 3:
                let i = ((my * 8 + y) * 64 + mx * 8 + x) * 3 + c
                if m < r.mcus:
                  doAssert buf[i] == fb[i], "good MCU differs"
                else:
                  doAssert buf[i] == fill, "bad MCU not filled"
    doAssert seenPartial > 20
    # a damaged byte in the middle: damaged or ok, valid picture either way
    var dm = d
    dm[d.len div 2] = dm[d.len div 2] xor 0xFF
    let r = decodeFull(dm, Stored)[0]
    doAssert r.status in {jsOk, jsDamaged, jsTruncated} and r.written > 0
    # damage right at the start of the scan data
    var early = d
    let ds = sosAt(d) + 2 + be16(d, sosAt(d) + 2)
    early[ds] = 0xFF
    early[ds + 1] = 0xDA # a marker inside the data
    let (r2, b2) = decodeFull(early, JpegOptions(output: joStored, fill: 7))
    doAssert r2.status == jsDamaged and r2.mcus == 0 and r2.written == 64 * 48 * 3
    for b in b2:
      doAssert b == 7

  block restarts:
    let d = fixture("enc_rst_fill_48x24")
      # 6 MCUs, an interval of 2, fill bytes before markers
    let ss = sosAt(d)
    var marks: seq[int]
    for i in ss + 10 ..< d.len - 1:
      if d[i] == 0xFF and d[i + 1] >= 0xD0 and d[i + 1] <= 0xD7:
        marks.add i + 1
    doAssert marks.len == 2, $marks.len
    # out of order: the second marker where the first belongs, so the second interval
    # is lost and its data stand for the third
    var o = d
    o[marks[0]] = 0xD1
    var r = decodeFull(o, Stored)[0]
    doAssert r.status == jsDamaged and r.mcus == 4, $r.status & " " & $r.mcus
    o = d
    o[marks[1]] = 0xD0
    r = decodeFull(o, Stored)[0]
    doAssert r.status == jsDamaged and r.mcus == 4
    # a marker that is not a restart marker, and a missing one
    o = d
    o[marks[0]] = 0xE1
    r = decodeFull(o, Stored)[0]
    doAssert r.status == jsDamaged and r.mcus == 2
    o = d
    o = o[0 ..< marks[0] - 1] & o[marks[0] + 1 ..< o.len]
    r = decodeFull(o, Stored)[0]
    # the fill byte left in front makes another marker of the data behind it
    doAssert r.status == jsDamaged and r.mcus == 2, $r.status & " " & $r.mcus
    # an interval of 3 set by a changed DRI: the markers come at the wrong places
    var dri = d
    for (m, s, e) in segments(d):
      if m == 0xDD:
        dri[s + 5] = 3
    r = decodeFull(dri, Stored)[0]
    doAssert r.status != jsOk

  # ---------------------------------------------------------------- hostile input

  block coefficient_limit:
    checkCoefLimits()

  block cut_at_every_byte:
    for name in [
      "ycc420_17x33_q75", "grey_7x5_q75", "enc_420_nonint_35x19", "cmyk_17x9_q50",
      "enc_rst_fill_48x24",
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let size = outputSize(pk.info, Stored)
      var partial = 0
      for n in 0 .. d.len:
        let (r, _) = decode(d.toOpenArray(0, n - 1), Stored, size)
        if r.status == jsOk:
          doAssert r.mcus == r.mcusTotal
        if r.written > 0:
          doAssert r.written == size
          if r.mcus < r.mcusTotal:
            inc partial
        let p = peekJpeg(d.toOpenArray(0, n - 1))
        doAssert p.status in {jsOk, jsNotJpeg, jsTruncated, jsNoFrame}, $p.status
      doAssert partial > 0, name

  block every_single_byte_change:
    # every one of the 255 other values at every byte of the smallest file, ten
    # well-chosen values (limits, one bit and one step off) at every byte of two more
    for name in ["grey_7x5_q75", "ycc420_7x5_q75", "enc_h4_sampling_41x9"]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let size = outputSize(pk.info, Stored)
      var m = d
      var count = 0
      for i in 0 ..< d.len:
        let was = d[i]
        for k in 0 .. 255:
          let v =
            if name == "grey_7x5_q75":
              byte(k)
            else:
              case k
              of 0:
                0'u8
              of 1:
                1
              of 2:
                0x7F
              of 3:
                0x80
              of 4:
                0xFE
              of 5:
                0xFF
              of 6:
                was xor 1
              of 7:
                was xor 0x80
              of 8:
                was + 1
              of 9:
                was - 1
              else:
                was
          if v != was and (name == "grey_7x5_q75" or k < 10):
            m[i] = v
            let (r, _) =
              decode(m, JpegOptions(output: joStored, maxSamples: 1 shl 16), size)
            if r.status == jsOk:
              doAssert r.mcus == r.mcusTotal
            inc count
        m[i] = was
      doAssert count > 3000

  block random_splices:
    var names: seq[seq[byte]]
    for f in fixtures():
      if f.w * f.h <= 64 * 48:
        names.add fixture(f.name)
    var rng = Lcg(s: 12345)
    for iter in 0 ..< 1500:
      let a = names[rng.next() mod names.len]
      let b = names[rng.next() mod names.len]
      var s = a[0 ..< rng.next() mod (a.len + 1)]
      let from2 = rng.next() mod (b.len + 1)
      s.add b[from2 ..< min(b.len, from2 + rng.next() mod (b.len + 1))]
      if rng.next() mod 3 == 0 and s.len > 0:
        s[rng.next() mod s.len] = byte(rng.next() and 255)
      let (r, _) =
        decode(s, JpegOptions(output: joStored, maxSamples: 1 shl 20), 64 * 48 * 4)
      if r.status == jsOk:
        doAssert r.mcus == r.mcusTotal
      let p = peekJpeg(s, JpegOptions(output: joStored, maxSamples: 1 shl 20))
      doAssert p.status != jsOk or p.info.width > 0

  block random_bytes_after_header:
    # garbage entropy data behind a good header: never a crash, always a valid picture
    var rng = Lcg(s: 99)
    for name in ["ycc420_64x48_q75", "ycc444_64x48_q30", "grey_64x48_q75"]:
      let d = fixture(name)
      let ds = sosAt(d) + 2 + be16(d, sosAt(d) + 2)
      let size = outputSize(peekJpeg(d).info, Stored)
      for iter in 0 ..< 100:
        var g = d
        for i in ds ..< g.len:
          g[i] = byte(rng.next() and 255)
        let (r, _) = decode(g, JpegOptions(output: joStored, fill: 9), size)
        doAssert r.status in {jsOk, jsDamaged, jsTruncated}
        doAssert r.written == size

  block unusual_and_edge:
    # a stream ending right after the last MCU, without the EOI marker, is whole
    let d = fixture("ycc420_64x48_q75")
    let r = decodeFull(d[0 ..< d.len - 2], Stored)[0]
    doAssert r.ok
    # trailing bytes after EOI are ignored
    let r2 = decodeFull(d & @[1'u8, 2, 3, 0xFF, 0xD8], Stored)[0]
    doAssert r2.ok
    # an APP and a COM segment of 60000 bytes are skipped
    var pad = @[0xFF'u8, 0xFE, 0xEA, 0x62] & newSeq[byte](0xEA62 - 2)
    let withPad = d[0 ..< 2] & pad & d[2 ..< d.len]
    doAssert decodeFull(withPad, Stored)[0].ok
    # an output buffer larger than needed: only the picture is written
    let (r3, buf) = decode(d, Stored, 64 * 48 * 3 + 100)
    doAssert r3.ok and r3.written == 64 * 48 * 3
    doAssert buf.len == 64 * 48 * 3 + 100
  block narrow_chroma:
    # chroma 1 to 5 samples wide: libjpeg uses the triangle filter only above 2
    # samples (the fixtures ycc42?_Nx19_q96 are those of width 1..5)
    var n = 0
    for f in fixtures():
      if f.name.endsWith("x19_q96"):
        inc n
    doAssert n == 10

  block caps_and_output:
    # a stream of a few bytes that claims 20000 x 20000: refused at the frame header
    # by the default limits, in far less than a millisecond of work
    let claim = @[
      0xFF'u8, 0xD8, 0xFF, 0xC0, 0, 11, 8, 0x4E, 0x20, 0x4E, 0x20, 1, 1, 0x11, 0, 0xFF,
      0xD9,
    ]
    let t0 = epochTime()
    for i in 0 ..< 1000:
      doAssert peekJpeg(claim).status == jsTooLarge
      var tiny: array[16, byte]
      doAssert decodeJpeg(claim, tiny, Stored).status == jsTooLarge
    doAssert epochTime() - t0 < 0.5
    # the output counts against the limit too: grey 7 x 5 is 35 samples, as RGBA 140
    let grey = fixture("grey_7x5_q75")
    doAssert decode(grey, JpegOptions(output: joStored, maxSamples: 100), 35)[0].ok
    for o in [joRgb, joRgba]:
      let (r, _) = decode(grey, JpegOptions(maxSamples: 100, output: o), 7 * 5 * 4)
      doAssert r.status == jsTooLarge and r.written == 0, $o
    doAssert decode(grey, JpegOptions(maxSamples: 140, output: joRgba), 140)[0].ok
    doAssert JpegOptions().maxSamples == 1 shl 28

  block inverted_option:
    let cm = fixture("cmyk_17x9_q50")
    let bare = dropSegment(cm, 0xEE)
    let want = JpegOptions(output: joRgb)
    let (_, auto) = decodeFull(cm, want)
    let (_, no) = decodeFull(cm, JpegOptions(output: joRgb, inverted: jiNo))
    let (_, yes) = decodeFull(bare, JpegOptions(output: joRgb, inverted: jiYes))
    let (_, bareAuto) = decodeFull(bare, want)
    doAssert no == bareAuto and yes == auto and no != auto
    doAssert peekJpeg(cm).info.inverted and not peekJpeg(bare).info.inverted
    # the same on the grey output
    doAssert decodeFull(cm, JpegOptions(output: joGrey, inverted: jiNo))[1] !=
      decodeFull(cm, JpegOptions(output: joGrey))[1]

  block four_components_rule:
    let cm = fixture("cmyk_17x9_q50")
    var ad = -1
    for (m, s, e) in segments(cm):
      if m == 0xEE:
        ad = s + 4 + 11
    for (t, c) in [(0, jcCmyk), (1, jcYcck), (2, jcYcck), (7, jcYcck)]:
      doAssert peekJpeg(patched(cm, ad, byte(t))).info.colour == c, $t
    # JFIF with four components and no Adobe segment is CMYK, not inverted
    let j = peekJpeg(fixture("enc_cmyk_jfif_24x16")).info
    doAssert j.jfif and not j.adobe and j.colour == jcCmyk and not j.inverted

  block jfif_length:
    # the JFIF segment needs 14 bytes after its length, as in libjpeg
    let d = fixture("ycc444_7x5_q75")
    doAssert peekJpeg(d).info.jfif
    var short = @[
      0xFF'u8,
      0xD8,
      0xFF,
      0xE0,
      0,
      11,
      byte('J'),
      byte('F'),
      byte('I'),
      byte('F'),
      0,
      1,
      1,
      0,
      0,
    ]
    for (m, s, e) in segments(d):
      if m != 0xE0 and m != 0xD8:
        short.add d[s ..< e]
    short.add d[segments(d)[^1][2] ..< d.len]
    doAssert not peekJpeg(short).info.jfif

  block scanned_twice:
    # a component scanned again: refused, and quickly (500 repeats of one scan)
    let d = fixture("enc_420_nonint_35x19")
    var sos: seq[int]
    for i in 0 ..< d.len - 1:
      if d[i] == 0xFF and d[i + 1] == 0xDA:
        sos.add i
    doAssert sos.len == 3
    var rep = d[0 ..< sos[1]]
    for i in 0 ..< 500:
      rep.add d[sos[0] ..< sos[1]]
    rep.add [0xFF'u8, 0xD9]
    let t0 = epochTime()
    let r = decodeFull(rep, Stored)[0]
    doAssert r.status == jsBadScan and r.written > 0, $r.status
    doAssert epochTime() - t0 < 0.5

  block all_ones_code:
    # a table whose longest code would be all ones is refused, as libjpeg does
    proc dht(counts: openArray[int]): seq[byte] =
      var n = 0
      for c in counts:
        n += c
      result = @[0xFF'u8, 0xD8, 0xFF, 0xC4, 0, byte(2 + 1 + 16 + n), 0x00]
      for i in 0 ..< 16:
        result.add(
          if i < counts.len:
            byte(counts[i])
          else:
            0'u8
        )
      for i in 0 ..< n:
        result.add byte(i)
      result.add [0xFF'u8, 0xD9]

    var t = JpegTables()
    doAssert readJpegTables(dht([2]), t) == jsBadTable # codes 0 and 1: 1 is all ones
    doAssert readJpegTables(dht([1]), t) == jsOk
    doAssert readJpegTables(dht([0, 3]), t) == jsOk # 00 01 10
    doAssert readJpegTables(dht([0, 4]), t) == jsBadTable # 00 01 10 11
    doAssert readJpegTables(dht([1, 1]), t) == jsOk # 0 10
    doAssert readJpegTables(dht([1, 2]), t) == jsBadTable # 0 10 11
    doAssert readJpegTables(dht([1, 0, 1]), t) == jsOk

  block fringe_next_to_bad_mcus:
    # 4:2:0 and 4:2:2 streams cut at many places: luma of every good MCU equals the
    # full decode; so does chroma wherever the MCU's neighbours are good as well
    # (the triangle filter looks one sample into the next MCU); next to a bad MCU the
    # chroma is that of the picture edge, never that of an empty plane
    for (name, mw, mh) in [
      ("ycc420_64x48_q75", 16, 16),
      ("ycc422_64x48_q75", 16, 8),
      ("ycc420_17x33_q75", 16, 16),
    ]:
      let d = fixture(name)
      let pk = peekJpeg(d)
      let w = pk.info.width
      let h = pk.info.height
      let mx = (w + mw - 1) div mw
      let my = (h + mh - 1) div mh
      let (full, fb) = decodeFull(d, Stored)
      doAssert full.ok
      var cuts = 0
      for cut in countup(sosAt(d) + 30, d.len - 3, 11):
        let (r, buf) = decodeFull(
          d.toOpenArray(0, cut - 1), JpegOptions(output: joStored, fill: 0x55)
        )
        if r.mcus > 0 and r.mcus < r.mcusTotal:
          inc cuts
          for y in 0 ..< h:
            for x in 0 ..< w:
              let m = (y div mh) * mx + x div mw
              if m < r.mcus:
                var inner = true
                for dy in -1 .. 1:
                  for dx in -1 .. 1:
                    let ny = y div mh + dy
                    let nx = x div mw + dx
                    if ny >= 0 and ny < my and nx >= 0 and nx < mx and
                        ny * mx + nx >= r.mcus:
                      inner = false
                for c in 0 ..< 3:
                  let i = (y * w + x) * 3 + c
                  if c == 0 or inner:
                    doAssert buf[i] == fb[i],
                      name & ": good MCU differs at " & $(x, y, c, r.mcus, inner)
      doAssert cuts > 5, name

  block fill_alpha:
    let d = fixture("ycc444_64x48_q75")
    let (full, fb) =
      decodeFull(d.toOpenArray(0, d.len div 2), JpegOptions(output: joRgba))
    doAssert full.status == jsTruncated and full.mcus > 0 and full.mcus < 48
    for (fa, label) in [(byte(0), "default"), (byte(77), "stated")]:
      let (r, b) = decodeFull(
        d.toOpenArray(0, d.len div 2),
        JpegOptions(output: joRgba, fill: 9, fillAlpha: fa),
      )
      var bad = 0
      for m in r.mcus ..< 48:
        let x = (m mod 8) * 8
        let y = (m div 8) * 8
        let i = (y * 64 + x) * 4
        doAssert b[i] == 9 and b[i + 1] == 9 and b[i + 2] == 9 and b[i + 3] == fa, label
        inc bad
      doAssert bad > 0
      doAssert b[3] == 255 or r.mcus == 0
    doAssert fb.len == 64 * 48 * 4

  block decoder_reuse:
    # 100 tiles of one size through one JpegDecoder: the first allocates, the rest do not,
    # and every result equals that of a fresh decoder
    let names = [
      "ycc444_64x48_q75", "ycc420_64x48_q75", "ycc422_64x48_q75", "grey_64x48_q75",
      "ycc420_64x48_rst2", "rgb_64x48_q95",
    ]
    var dec: JpegDecoder
    var mem = newSeq[byte](64 * 48 * 4)
    template allocs(): int =
      cast[tuple[allocs, deallocs: int]](getAllocStats()).allocs

    for nm in names:
      let d = fixture(nm)
      # warm: the largest output first
      doAssert decodeJpeg(dec, d, mem, JpegOptions(output: joRgba)).ok
    var tilesData: seq[seq[byte]]
    for nm in names:
      tilesData.add fixture(nm)
    let before = allocs()
    for i in 0 ..< 100:
      let r =
        decodeJpeg(dec, tilesData[i mod names.len], mem, JpegOptions(output: joRgba))
      doAssert r.ok
    doAssert allocs() - before == 0, "allocations: " & $(allocs() - before)
    for nm in names:
      let d = fixture(nm)
      var a = newSeq[byte](64 * 48 * 4)
      var b = newSeq[byte](64 * 48 * 4)
      doAssert decodeJpeg(dec, d, a, JpegOptions(output: joRgba)).ok
      doAssert decodeJpeg(d, b, JpegOptions(output: joRgba)).ok
      doAssert a == b, nm
    # a decoder that failed once decodes the next picture
    doAssert decodeJpeg(dec, [0xFF'u8, 0xD8], mem, Stored).status == jsNoFrame
    doAssert decodeJpeg(dec, tilesData[0], mem, Stored).ok

  block cut_stream_contract:
    # A good MCU never depends on what was not decoded: the same cut stream decoded by a
    # fresh decoder, by one that held the full picture before, and by one that held a
    # noise picture gives bit-identical output (the bad MCUs are the fill in all three).
    let noise = fixture("ycc444_64x48_q30")
    var cases = 0
    for f in fixtures():
      block per_fixture:
        let d = fixture(f.name)
        let o = JpegOptions(output: joStored, fill: 0x55)
        let size = f.w * f.h * f.comps
        let first = sosAt(d) + 10
        let last = d.len - 3
        var dirtyFull: JpegDecoder
        var dirtyNoise: JpegDecoder
        var mem = newSeq[byte](max(size, 64 * 48 * 3))
        doAssert decodeJpeg(dirtyFull, d, mem, o).ok
        for k in 0 ..< 24:
          let cut = first + (last - first) * k div 23
          let (r0, b0) = decode(d.toOpenArray(0, cut - 1), o, size)
          var b1 = newSeq[byte](size)
          var b2 = newSeq[byte](size)
          var mem2 = newSeq[byte](64 * 48 * 3)
          doAssert decodeJpeg(dirtyNoise, noise, mem2, Stored).ok
          let r1 = decodeJpeg(dirtyFull, d.toOpenArray(0, cut - 1), b1, o)
          let r2 = decodeJpeg(dirtyNoise, d.toOpenArray(0, cut - 1), b2, o)
          doAssert r0.status == r1.status and r0.mcus == r1.mcus and r0.mcus == r2.mcus
          doAssert b1 == b0, f.name & ": cut " & $cut & " depends on the old planes"
          doAssert b2 == b0,
            f.name & ": cut " & $cut & " depends on noise in the planes"
          inc cases
    doAssert cases > 1000

  block peek_agrees_with_decode:
    # peek applies the limits decode applies: no jsOk for an output that decode refuses
    let grey = fixture("grey_7x5_q75")
    var g = grey
    let sof = sofAt(g)
    g[sof + 5] = 0x40 # 16384 x 16384: 2^28 samples, at the default limit
    g[sof + 6] = 0
    g[sof + 7] = 0x40
    g[sof + 8] = 0
    doAssert peekJpeg(g, Stored).status == jsOk
    doAssert peekJpeg(g, JpegOptions(output: joRgb)).status == jsTooLarge
    doAssert peekJpeg(g, JpegOptions(output: joRgba)).status == jsTooLarge
    var c = fixture("ycc444_7x5_q75")
    let s2 = sofAt(c) # 8192 x 10922 colour
    c[s2 + 5] = 0x2A
    c[s2 + 6] = 0xAA
    c[s2 + 7] = 0x20
    c[s2 + 8] = 0
    doAssert peekJpeg(c).status == jsOk
    doAssert peekJpeg(c, JpegOptions(output: joRgb)).status == jsOk
    doAssert peekJpeg(c, JpegOptions(output: joRgba)).status == jsTooLarge
    doAssert decode(c, JpegOptions(output: joRgba), 100)[0].status == jsTooLarge
    # the colour model and output are checked as well
    doAssert peekJpeg(fixture("ycc444_7x5_q75"), JpegOptions(output: joCmyk)).status ==
      jsBadColour
    doAssert peekJpeg(
      fixture("ycc444_7x5_q75"), JpegOptions(output: joStored, colour: jcCmyk)
    ).status == jsBadColour

  block limits_at_the_extremes:
    # a sample limit of high(int): no overflow, the picture decodes; a frame of
    # 65535 x 65535 is then refused only for want of a buffer
    let d = fixture("ycc420_17x33_q75")
    doAssert decode(
      d, JpegOptions(output: joStored, maxSamples: high(int)), 17 * 33 * 3
    )[0].ok
    doAssert peekJpeg(d, JpegOptions(output: joStored, maxSamples: high(int))).status ==
      jsOk
    var big = d
    let sof = sofAt(big)
    for i in 5 .. 8:
      big[sof + i] = 0xFF
    let (r, _) = decode(big, JpegOptions(output: joStored, maxSamples: high(int)), 100)
    doAssert r.status == jsBufferSize and r.written == 0

  block refused_size_is_reported:
    # a frame refused for its size says what it claimed
    let claim = @[
      0xFF'u8, 0xD8, 0xFF, 0xC0, 0, 11, 8, 0x40, 0, 0x4E, 0x20, 1, 1, 0x11, 0, 0xFF,
      0xD9,
    ]
    let p = peekJpeg(claim)
    doAssert p.status == jsTooLarge and p.info.width == 0x4E20 and
      p.info.height == 0x4000 and p.info.components == 1
    var tiny: array[8, byte]
    let r = decodeJpeg(claim, tiny, Stored)
    doAssert r.status == jsTooLarge and r.info.width == 0x4E20 and
      r.info.height == 0x4000

  echo "tjpegreadhostile: ok"

when isMainModule:
  main()
