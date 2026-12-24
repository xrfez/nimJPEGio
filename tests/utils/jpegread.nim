## Reads fixtures, decodes into a guarded buffer, and cuts header segments for the reader tests.
## Every decode runs with a guard of bytes after the buffer, checked each time.

import std/[os, strutils]
import nimJPEGio

# Two parents: this file is tests/utils, the fixtures are tests/data/jpeg.
const
  Dir* = currentSourcePath().parentDir.parentDir / "data" / "jpeg"
  Guard = 64

proc readBytes*(path: string): seq[byte] =
  let s = readFile(path)
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc fixture*(name: string): seq[byte] =
  readBytes(Dir / name & ".jpg")

type Lcg* = object
  s*: uint64

proc next*(r: var Lcg): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int(r.s shr 33)

proc decode*(
    data: openArray[byte],
    opts: JpegOptions,
    size: int,
    tables = JpegTables(),
    useTables = false,
): (JpegResult, seq[byte]) =
  ## Decodes into a buffer of `size` bytes with a guard behind it.
  var mem = newSeq[byte](size + Guard)
  for i in size ..< mem.len:
    mem[i] = 0xA5
  var res: JpegResult
  if useTables:
    res = decodeJpeg(data, tables, mem.toOpenArray(0, size - 1), opts)
  else:
    res = decodeJpeg(data, mem.toOpenArray(0, size - 1), opts)
  for i in size ..< mem.len:
    doAssert mem[i] == 0xA5, "wrote past the buffer"
  doAssert res.written <= size
  mem.setLen(size)
  result = (res, mem)

proc decodeFull*(data: openArray[byte], opts: JpegOptions): (JpegResult, seq[byte]) =
  let pk = peekJpeg(data)
  doAssert pk.status == jsOk, $pk.status
  result = decode(data, opts, outputSize(pk.info, opts.output))

proc maxDiff*(a, b: openArray[byte]): int =
  doAssert a.len == b.len, "lengths " & $a.len & " and " & $b.len
  for i in 0 ..< a.len:
    result = max(result, abs(int(a[i]) - int(b[i])))

type Fix* = object
  name*: string
  w*, h*, comps*: int
  colour*: string
  hasRgb*: bool

proc fixtures*(): seq[Fix] =
  for line in lines(Dir / "index.txt"):
    let f = line.split(' ')
    result.add Fix(
      name: f[0],
      w: parseInt(f[1]),
      h: parseInt(f[2]),
      comps: parseInt(f[3]),
      colour: f[4],
      hasRgb: f[5] == "1",
    )

proc colourOf*(s: string): JpegColour =
  case s
  of "grey": jcGrey
  of "ycbcr": jcYCbCr
  of "rgb": jcRgb
  of "cmyk": jcCmyk
  else: jcYcck

proc be16*(d: openArray[byte], p: int): int =
  (int(d[p]) shl 8) or int(d[p + 1])

proc segments*(d: openArray[byte]): seq[(int, int, int)] =
  ## (marker, start, end) of each header segment up to and including the SOS.
  var p = 2
  while p + 4 <= d.len and d[p] == 0xFF:
    let m = int(d[p + 1])
    let e = p + 2 + be16(d, p + 2)
    result.add (m, p, e)
    p = e
    if m == 0xDA:
      break

proc splitTables*(d: openArray[byte]): (seq[byte], seq[byte]) =
  ## A tables-only stream and the image stream without DQT and DHT.
  var tabs = @[0xFF'u8, 0xD8]
  var img = @[0xFF'u8, 0xD8]
  var last = 2
  for (m, s, e) in segments(d):
    if m == 0xDB or m == 0xC4:
      tabs.add d[s ..< e]
    else:
      img.add d[s ..< e]
    last = e
  tabs.add [0xFF'u8, 0xD9]
  img.add d[last ..< d.len]
  result = (tabs, img)

proc dropSegment*(d: openArray[byte], marker: int): seq[byte] =
  result = @[0xFF'u8, 0xD8]
  var last = 2
  for (m, s, e) in segments(d):
    if m != marker:
      result.add d[s ..< e]
    last = e
  result.add d[last ..< d.len]

proc headerSegment*(d: openArray[byte], marker: int): seq[byte] =
  for (m, s, e) in segments(d):
    if m == marker:
      return @d[s ..< e]
  doAssert false, "missing header segment " & toHex(marker, 2)

proc sofAt*(d: openArray[byte]): int =
  for (m, s, _) in segments(d):
    if m >= 0xC0 and m <= 0xC2:
      return s
  result = -1

proc sosAt*(d: openArray[byte]): int =
  for (m, s, _) in segments(d):
    if m == 0xDA:
      return s
  result = -1

proc isProgressive*(name: string): bool =
  name.startsWith("progressive") or name.startsWith("enc_prog")

type Scan* = object
  start*, hdrEnd*, stop*: int
    ## the SOS marker, the first entropy-coded byte, the next marker

proc scanSpans*(d: openArray[byte]): seq[Scan] =
  ## Every scan of a stream: from its SOS marker to the marker that follows its data.
  var p = 2
  while p + 4 <= d.len:
    if d[p] != 0xFF:
      break
    let m = int(d[p + 1])
    if m == 0xD9:
      break
    let e = p + 2 + be16(d, p + 2)
    if m == 0xDA:
      var q = e
      while q + 1 < d.len and
          not (
            d[q] == 0xFF and d[q + 1] != 0 and
            not (d[q + 1] >= 0xD0 and d[q + 1] <= 0xD7) and d[q + 1] != 0xFF
          )
      :
        inc q
      result.add Scan(start: p, hdrEnd: e, stop: min(q, d.len))
      p = q
    else:
      p = e

proc replaceScanHeader*(d: openArray[byte], n: int, body: openArray[byte]): seq[byte] =
  ## The stream with the header of scan `n` replaced by one with this body (from the
  ## component count on).
  let sp = scanSpans(d)
  result = @d[0 ..< sp[n].start]
  result.add [0xFF'u8, 0xDA, byte((body.len + 2) shr 8), byte((body.len + 2) and 255)]
  result.add body
  result.add d[sp[n].hdrEnd ..< d.len]

proc scanBody*(d: openArray[byte], n: int): seq[byte] =
  let sp = scanSpans(d)
  @d[sp[n].start + 4 ..< sp[n].hdrEnd]

proc upToScan*(d: openArray[byte], n: int): seq[byte] =
  ## The stream with only its first `n` scans, closed by an end of image.
  let sp = scanSpans(d)
  result = @d[0 ..< (if n < sp.len: sp[n].start else: sp[^1].stop)]
  result.add [0xFF'u8, 0xD9]

proc patched*(d: openArray[byte], at: int, v: byte): seq[byte] =
  result = @d
  result[at] = v
