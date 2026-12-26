## Generated and damaged JPEG streams exercise the same probe as libFuzzer.
## Writing one byte beyond the output slice breaks the trailing guard check.
## Run with -d:jpegChecked for bounds checks inside the decoder kernels.
##
## Seen to fail: the decoder's `dstLen < size` refusal removed ("decoded.written in 0 .. size");
## a byte written after the output slice ("wrote past the buffer"), also on the BGR and
## BGRA path (seen only since every output is drawn: the draw is `high(JpegOutput)`).
## Checking JpegDecoder in place of Huff failed at compile time.
## Without two components in the pool: "no picture of two components".
## Seen to fail: filtering `fourComps` to three components: "few joCmyk pictures written".
## Ending each prefix at size instead of size - 1 failed with an IndexDefect.
## Seen to fail: the draw of `JpegOutput` put back to the first five values (`joBgr` and
## `joBgra` never decoded to pixels), by the output check at the end.
## That check covers the draw in this file, not `optionsOf` in tests/utils/jpegprobe.nim,
## which the libFuzzer target uses.
## The draw of `stride` or `bottomUp` left out: "few pictures with a stride", "few pictures
## from the bottom". A stride or an order that `emit` ignores: "a wrong row".
## One picture in three is read a few rows at a time too. The draw of it left out: "few
## pictures by rows". Rows ready but past the buffer
## taken for written: an IndexDefect.

import nimJPEGio

static:
  doAssert not declared(Huff)
  doAssert not declared(BitReader)
  doAssert not declared(runScan)
  doAssert not declared(PictureRows)
  doAssert not compiles(default(JpegDecoder).planes)
  doAssert not compiles(default(JpegTables).quant)
  doAssert not compiles(default(JpegRows).picture)

import std/[algorithm, assertions, os, sequtils]
import utils/[jpegprobe, jpegwrite]

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  Count = 1500
  Seed = 1

type Lcg = object
  s: uint64

proc next(r: var Lcg, n: int): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int((r.s shr 33) mod uint64(n))

proc bytesOf(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc poolOf(r: var Lcg): seq[seq[byte]] =
  var paths: seq[string] = @[]
  for folder in [Dir, Dir / "twocomp"]:
    for path in walkFiles(folder / "*.jpg"):
      paths.add path
  paths.sort()
  for f in paths:
    result.add bytesOf(readFile(f))
  for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48), (131, 69), (203, 18)]:
    for comps in 1 .. 3:
      var pic = newSeq[byte](w * h * comps)
      let kind = r.next 5
      let period = [1, 2, 4, 8][r.next 4]
      for y in 0 ..< h:
        for x in 0 ..< w:
          for c in 0 ..< comps:
            let smooth = ((x * (c + 2) + y * 3) and 255)
            pic[(y * w + x) * comps + c] = byte(
              if kind == 0:
                smooth
              elif kind == 1:
                (smooth + r.next 40) and 255
              elif kind == 2:
                r.next 256
              else:
                ((x div period + y div period) and 1) * (if kind == 3: 255 else: 200)
            )
      for (hs, vs) in [
        ([1, 1, 1], [1, 1, 1]),
        ([2, 1, 1], [2, 1, 1]),
        ([2, 1, 1], [1, 1, 1]),
        ([1, 1, 1], [2, 1, 1]),
        ([4, 1, 1], [1, 1, 1]),
        ([2, 1, 1], [2, 2, 2]),
        ([4, 2, 1], [2, 1, 1]),
      ]:
        if comps > 1 or hs[0] == 1:
          for script in ScriptKind:
            let rst = [0, 0, 1, 3, 7][r.next 5]
            result.add encodeJpeg(
              JpegSpec(
                width: w,
                height: h,
                comps: comps,
                h: hs,
                v: vs,
                script: script,
                restart: rst,
                quality: [30 + r.next 70, 100, 100, 95][r.next 4],
              ),
              pic,
            )

proc scanStart(d: openArray[byte]): int =
  ## Where the first scan's data begins (the length of the headers), or 0.
  var p = 2
  while p + 4 <= d.len:
    if d[p] != 0xFF:
      return 0
    let m = int(d[p + 1])
    let n = (int(d[p + 2]) shl 8) or int(d[p + 3])
    p += 2 + n
    if m == 0xDA:
      return min(p, d.len)
  result = 0

proc mutate(r: var Lcg, pool: seq[seq[byte]], src: seq[byte]): seq[byte] =
  result = src
  let n = result.len
  let body = scanStart(result)
  case r.next 14
  of 0, 1, 12, 13:
    discard
  of 2, 3:
    result.setLen(r.next(n) + 1)
  of 4:
    for _ in 0 .. r.next 4:
      result[r.next n] = byte(r.next 256)
  of 5, 6, 7:
    if body > 0 and body < n:
      for _ in 0 .. r.next 3:
        result[body + r.next(n - body)] = byte(r.next 256)
  of 8:
    if body > 0 and body < n:
      let at = body + r.next(n - body)
      if r.next(2) == 0:
        for _ in 0 .. r.next 3:
          if at < result.len:
            result.delete(at)
      else:
        for _ in 0 .. r.next 3:
          result.insert(byte(r.next 256), at)
  of 9:
    let other = pool[r.next pool.len]
    let a = r.next(n) + 1
    let b = r.next(other.len)
    result = result[0 ..< a] & other[b .. ^1]
  of 10:
    if body > 0 and body < n:
      for _ in 0 .. r.next 6:
        let at = body + r.next(n - body)
        result[at] = [byte 0, 0xFF, 0xFF, 0xD0 + byte(r.next 8)][r.next 4]
  else:
    for _ in 0 .. r.next 2:
      result[r.next(min(n, 200))] = byte(r.next 256)

proc drawStream(
    r: var Lcg, pool, fourComps: seq[seq[byte]], output: JpegOutput
): seq[byte] =
  ## A stream of the pool, often damaged. Only four components decode to `joCmyk`, and
  ## few streams have them: half of its draws take one, the rest keep refusals covered.
  if output == joCmyk and r.next(2) == 0:
    result = mutate(r, pool, fourComps[r.next fourComps.len])
  else:
    result = mutate(r, pool, pool[r.next pool.len])

proc splitTables(d: openArray[byte]): (seq[byte], seq[byte], bool) =
  ## A stream as its tables and the rest (false when it is not made of whole segments).
  var tabs = @[byte 0xFF, 0xD8]
  var rest = @[byte 0xFF, 0xD8]
  var p = 2
  while p + 4 <= d.len and d[p] == 0xFF:
    let m = int(d[p + 1])
    let n = (int(d[p + 2]) shl 8) or int(d[p + 3])
    let e = min(p + 2 + n, d.len)
    if m in [0xC4, 0xDB]:
      tabs.add d[p ..< e]
    else:
      rest.add d[p ..< e]
    p = e
    if m == 0xDA:
      rest.add d[p .. ^1]
      tabs.add [byte 0xFF, 0xD9]
      return (tabs, rest, true)
  result = (tabs, rest, false)

proc main*() =
  var r = Lcg(s: uint64(Seed) * 0x9E3779B97F4A7C15'u64)
  let pool = poolOf(r)
  doAssert pool.len > 150
  let fourComps = pool.filterIt(peekJpeg(it).info.components == 4)
  exercise([])
  for name in [
    "grey_1x1_q75", "ycc420_17x33_q75", "progressive_420_7x5", "cmyk_17x9_q50"
  ]:
    let data = bytesOf(readFile(Dir / (name & ".jpg")))
    for size in 0 .. data.len:
      exercise(data.toOpenArray(0, size - 1))
  for stream in pool:
    exercise(stream)
  var dec: JpegDecoder
  var rows: JpegRows
  var good, partial, refused, ofTwo, byRows, cmykWritten = 0
  var outputs: set[JpegOutput]
  var padded, turned = 0
  for i in 0 ..< Count:
    let output = JpegOutput(r.next(ord(high(JpegOutput)) + 1))
    let data = drawStream(r, pool, fourComps, output)
    exercise(data)
    var opts = JpegOptions(
      output: output,
      colour: JpegColour(
        if r.next(8) == 0:
          r.next(6)
        else:
          0
      ),
      fill: byte(r.next(256)),
      fillAlpha: byte(r.next(256)),
      inverted: JpegInverted(r.next(3)),
      fancy: r.next(4) != 0,
      maxSamples:
        if r.next(10) == 0:
          1 shl 16
        else:
          1 shl 20,
      scale: JpegScale(r.next(4)),
      maxSourceBlocks:
        if r.next(10) == 0:
          8
        else:
          1 shl 22,
      bottomUp: r.next(2) == 0,
      fillGuesses: r.next(2) == 0,
    )
    opts.stride = drawStride(data, opts, r.next(1 shl 16))
    if i mod 8 == 0:
      dec = JpegDecoder()
    var stream = data
    var tables: JpegTables
    if r.next(5) == 0:
      let (tabs, rest, split) = splitTables(data)
      if split and readJpegTables(tabs, tables) == jsOk:
        stream = rest
      else:
        tables = JpegTables()
    let shortBy =
      if r.next(40) == 0:
        r.next(1024)
      else:
        0
    let (status, written) = probe(dec, stream, opts, tables, shortBy)
    if r.next(3) == 0 and probeRows(rows, stream, opts, tables, r.next(1 shl 20)) > 0:
      inc byRows
    case status
    of jsOk:
      inc good
      if peekJpeg(stream).info.components == 2:
        inc ofTwo
    of jsDamaged, jsTruncated:
      inc partial
    else:
      inc refused
    if written > 0:
      outputs.incl opts.output
      padded += ord(opts.stride != 0)
      turned += ord(opts.bottomUp)
      cmykWritten += ord(opts.output == joCmyk)
  doAssert good > Count div 10 and partial > Count div 20 and refused > Count div 20,
    "mix: " & $good & " ok, " & $partial & " partial, " & $refused & " refused"
  doAssert padded > Count div 10, "few pictures with a stride: " & $padded
  doAssert turned > Count div 10, "few pictures from the bottom: " & $turned
  doAssert byRows > Count div 10, "few pictures by rows: " & $byRows
  doAssert cmykWritten > 20, "few joCmyk pictures written: " & $cmykWritten
  doAssert ofTwo > 0, "no picture of two components"
  for output in JpegOutput:
    doAssert output in outputs, "no decode wrote pixels as " & $output

when isMainModule:
  main()
