## Without the JPEG module, compiling this test fails at the decoder import.
##
## The JPEG decoder (`nimJPEGio`) gives for 1500 fixed generated and damaged streams
## what `data/jpeg/parity.txt` records: the peek's status, then the decode's status,
## bytes written, MCU counts, the decode's headers and every byte of the buffer (and
## the guard behind it must stay). The peek's headers are not in the digest. When the
## decode wrote a scan (`written` > 0) and the peek said `jsOk`, each field of the
## peek's info is compared with the same field of the decode's, except `incomplete`
## (only a decode knows it). The digests were taken from an earlier, plainer version
## of the decoder, so they hold the output to it.
##
## The streams: every fixture of `tests/data/jpeg` (all scan kinds, samplings, restart
## intervals, four components, 16-bit tables), pictures of the test encoder
## (`tests/utils/jpegwrite`: baseline and progressive scripts, many samplings and sizes,
## restart intervals; noise, gradients and black and white checkerboards at the highest
## quality, whose coefficients reach the limit of the fast transform), and each of them
## cut, byte-changed (headers and entropy data), with bytes inserted or deleted, spliced
## with another stream, or filled with marker bytes. The output kind, colour model, fill
## values, `fancy` and the limits vary per decode. A decoder is kept between decodes (a
## fresh one every eighth time), and some streams go through `readJpegTables` and the
## abbreviated form.
##
## After a change that is meant to alter what is decoded, or a change to the fixtures or
## the encoder, `-d:jpegParityWrite` writes the file from the decoder as it now is.
## Four sequential streams previously refused with jsMissingTable now use Annex K.
## The pictures of 80 damaged sequential streams show what follows a bad code, where they
## were filled from there on. Their status and MCU counts stayed.
##
## Seen to fail: one IDCT output made 1 higher ("decoded otherwise"); the restart check
## left out of the decoder ("decoded otherwise").
## The encoder's streams must not hang on the last bit of a float: the pictures are made
## again with every float sum of the transform moved one unit in the last place up, and
## down.
## Seen to fail: the snapping taken out of the encoder's quantiser ("changed with the
## last bit").
##
## Changing one digit of the first output digest also failed ("stream 0: decoded otherwise").
## A peek restartInterval made 1 higher failed ("stream 0: peek restartInterval 1 decode 0").

import std/[algorithm, os, sequtils, strutils]
import nimJPEGio
import utils/jpegwrite

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  Digests = Dir / "parity.txt"
  Count = 1500
  Seed = 1
  Guard = 64

type Lcg = object
  s: uint64

proc next(r: var Lcg, n: int): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int((r.s shr 33) mod uint64(n))

proc bytesOf(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc poolOf(r: var Lcg, nudge = 0): seq[seq[byte]] =
  for f in sorted(toSeq(walkFiles(Dir / "*.jpg"))):
    result.add bytesOf(readFile(f))
  var pic: seq[byte]
  for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48), (131, 69), (203, 18)]:
    for comps in [1, 3]:
      pic = newSeq[byte](w * h * comps)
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
        if comps == 3 or hs[0] == 1:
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
                nudge: nudge,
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

type
  Digest = object ## FNV-1a over everything added.
    h: uint64 = 0xCBF29CE484222325'u64

  Case = object ## One stream and how it is to be decoded.
    data: seq[byte]
    opts: JpegOptions
    size: int ## of the output buffer
    fresh, abbreviated: bool

  Tally = object
    good, partial, refused: int

proc add(d: var Digest, data: openArray[byte]) =
  for b in data:
    d.h = (d.h xor uint64(b)) * 0x100000001B3'u64

proc add(d: var Digest, s: string) =
  d.add s.toOpenArrayByte(0, s.high)
  d.add [byte 0]

proc hex(d: Digest): string =
  toHex(uint32(d.h shr 32) xor uint32(d.h and 0xFFFF_FFFF'u64))

proc add(d: var Digest, info: JpegInfo) =
  # field by field: a field added to `JpegInfo` must not change every digest
  for v in [
    info.width,
    info.height,
    info.components,
    info.precision,
    info.adobeTransform,
    info.restartInterval,
    ord info.colour,
  ]:
    d.add $v
  for v in [info.progressive, info.incomplete, info.jfif, info.adobe, info.inverted]:
    d.add $v
  d.add $info.hSamp & $info.vSamp & $info.ids

proc pickCase(r: var Lcg, pool: seq[seq[byte]], i: int): Case =
  # the order of the draws is part of what the digests were taken with
  let data = mutate(r, pool, pool[r.next pool.len])
  let comps = peekJpeg(data).info.components
  let kind =
    if r.next(10) == 0 or comps == 0:
      r.next 5
    elif comps == 4:
      r.next 5
    else:
      r.next 4
  let colour =
    if r.next(8) == 0:
      r.next 6
    else:
      0
  let fill = byte(r.next 256)
  let fillAlpha = byte(r.next 256)
  let inverted = r.next 3
  let fancy = r.next(4) != 0
  let maxSamples =
    if r.next(10) == 0:
      1 shl 16
    else:
      1 shl 20
  let opts = JpegOptions(
    output: JpegOutput(kind),
    colour: JpegColour(colour),
    maxSamples: maxSamples,
    fill: fill,
    fillAlpha: fillAlpha,
    inverted: JpegInverted(inverted),
    fancy: fancy,
    # recorded at 500 scans: three of the recorded streams decode otherwise at the default of 100
    maxScans: 500,
  )
  result =
    Case(data: data, opts: opts, fresh: i mod 8 == 0, abbreviated: r.next(5) == 0)

proc checkPeekInfo(peeked, decoded: JpegInfo, stream: int) =
  ## Each header field, except `incomplete` (only a decode sets it).
  let n = "stream " & $stream & ": peek "
  doAssert peeked.width == decoded.width,
    n & "width " & $peeked.width & " decode " & $decoded.width
  doAssert peeked.height == decoded.height,
    n & "height " & $peeked.height & " decode " & $decoded.height
  doAssert peeked.components == decoded.components,
    n & "components " & $peeked.components & " decode " & $decoded.components
  doAssert peeked.precision == decoded.precision,
    n & "precision " & $peeked.precision & " decode " & $decoded.precision
  doAssert peeked.adobeTransform == decoded.adobeTransform,
    n & "adobeTransform " & $peeked.adobeTransform & " decode " & $decoded.adobeTransform
  doAssert peeked.restartInterval == decoded.restartInterval,
    n & "restartInterval " & $peeked.restartInterval & " decode " &
      $decoded.restartInterval
  doAssert peeked.colour == decoded.colour,
    n & "colour " & $peeked.colour & " decode " & $decoded.colour
  doAssert peeked.progressive == decoded.progressive,
    n & "progressive " & $peeked.progressive & " decode " & $decoded.progressive
  doAssert peeked.jfif == decoded.jfif,
    n & "jfif " & $peeked.jfif & " decode " & $decoded.jfif
  doAssert peeked.adobe == decoded.adobe,
    n & "adobe " & $peeked.adobe & " decode " & $decoded.adobe
  doAssert peeked.inverted == decoded.inverted,
    n & "inverted " & $peeked.inverted & " decode " & $decoded.inverted
  doAssert peeked.hSamp == decoded.hSamp,
    n & "hSamp " & $peeked.hSamp & " decode " & $decoded.hSamp
  doAssert peeked.vSamp == decoded.vSamp,
    n & "vSamp " & $peeked.vSamp & " decode " & $decoded.vSamp
  doAssert peeked.ids == decoded.ids,
    n & "ids " & $peeked.ids & " decode " & $decoded.ids

proc decodeCase(
    r: var Lcg, dec: var JpegDecoder, c: Case, i: int, tally: var Tally
): Digest =
  ## Decodes `c`, checks the peek's headers against the decode, and digests what came out.
  var stream = c.data
  var tables: JpegTables
  var useTables = false
  if c.abbreviated:
    let (tabs, rest, ok) = splitTables(c.data)
    if ok:
      result.add $readJpegTables(tabs, tables)
      stream = rest
      useTables = true
  let peeked = peekJpeg(stream, c.opts)
  result.add $peeked.status
  var size =
    if peeked.status == jsOk:
      outputSize(peeked.info, c.opts)
    else:
      16
  if r.next(40) == 0:
    size = r.next(size + 1)
  var mem = newSeq[byte](size + Guard)
  for j in 0 ..< mem.len:
    mem[j] =
      if j < size:
        byte((j * 7 + i) and 255)
      else:
        0xA5'u8
  if c.fresh:
    dec = JpegDecoder()
  var res: JpegResult
  if size > 0:
    if useTables:
      res = decodeJpeg(dec, stream, tables, mem.toOpenArray(0, size - 1), c.opts)
    else:
      res = decodeJpeg(dec, stream, mem.toOpenArray(0, size - 1), c.opts)
  for j in size ..< mem.len:
    doAssert mem[j] == 0xA5, "stream " & $i & ": wrote past the buffer"
  if peeked.status == jsOk and res.written > 0:
    checkPeekInfo(peeked.info, res.info, i)
  for v in [ord res.status, res.written, res.mcus, res.mcusTotal]:
    result.add $v
  result.add res.info
  result.add mem
  case res.status
  of jsOk:
    inc tally.good
  of jsDamaged, jsTruncated:
    inc tally.partial
  else:
    inc tally.refused

proc checkNudged(start: Lcg, pool: seq[seq[byte]]) =
  for nudge in [-1, 1]:
    var r = start
    let other = poolOf(r, nudge)
    doAssert other.len == pool.len
    var changed = 0
    for i in 0 ..< pool.len:
      if other[i] != pool[i]:
        inc changed
    doAssert changed == 0,
      $changed & " of " & $pool.len & " pictures changed with the last bit, nudge " &
        $nudge

proc checkColourEdge() =
  ## A colour picture whose luma coefficient lay exactly where the snapping turns while
  ## the planes held unsnapped samples.
  var pixels = newSeqWith(8 * 8 * 3, 128'u8)
  for (at, r, g, b) in [(0, 104, 48, 48), (56, 0, 56, 56), (63, 156, 156, 156)]:
    pixels[3 * at .. 3 * at + 2] = [byte(r), byte(g), byte(b)]
  var streams: seq[seq[byte]]
  for nudge in [0, -1, 1]:
    streams.add encodeJpeg(
      JpegSpec(
        width: 8,
        height: 8,
        comps: 3,
        h: [1, 1, 1],
        v: [1, 1, 1],
        quality: 100,
        nudge: nudge,
      ),
      pixels,
    )
  doAssert streams[0] == streams[1] and streams[0] == streams[2],
    "colour edge changed with the last bit"

proc main*() =
  var r = Lcg(s: uint64(Seed) * 0x9E3779B97F4A7C15'u64)
  let start = r
  let pool = poolOf(r)
  doAssert pool.len > 150, $pool.len
  checkNudged(start, pool)
  checkColourEdge()
  var dec: JpegDecoder
  var tally: Tally
  var lines: seq[string]
  for i in 0 ..< Count:
    let c = pickCase(r, pool, i)
    var input: Digest
    input.add c.data
    lines.add input.hex & " " & decodeCase(r, dec, c, i, tally).hex
  doAssert tally.good > Count div 10 and tally.partial > Count div 20 and
    tally.refused > Count div 20, "mix: " & $tally
  when defined(jpegParityWrite):
    writeFile(Digests, lines.join("\n") & "\n")
  else:
    let want = readFile(Digests).splitLines
    doAssert want.len == Count + 1, "digests: " & $want.len
    for i in 0 ..< Count:
      doAssert lines[i][0 ..< 8] == want[i][0 ..< 8],
        "stream " & $i & ": not the recorded stream (fixtures or encoder changed)"
      doAssert lines[i] == want[i], "stream " & $i & ": decoded otherwise than recorded"
  echo "tjpegparity: ok (", Count, " streams: ", tally, ")"

when isMainModule:
  main()
