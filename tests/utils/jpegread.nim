## Reads fixtures, decodes into a guarded buffer, and cuts header segments for the reader tests.
## Every decode runs with a guard of bytes after the buffer, checked each time.

import std/[os, strutils]
import nimJPEGio

# Two parents: this file is tests/utils, the fixtures are tests/data/jpeg.
const
  Dir* = currentSourcePath().parentDir.parentDir / "data" / "jpeg"
    ## Directory of the JPEG fixtures (`tests/data/jpeg`).
  Stored* = JpegOptions(output: joStored)
    ## Options that give the components as stored, everything else at its default.
  Guard = 64

proc readBytes*(path: string): seq[byte] =
  ## Reads the file at `path` as bytes.
  let s = readFile(path)
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc fixture*(name: string): seq[byte] =
  ## Reads fixture `name` (the `.jpg` in `Dir`).
  readBytes(Dir / name & ".jpg")

type Lcg* = object ## A linear congruential generator.
  s*: uint64 ## Its state.

proc next*(r: var Lcg): int =
  ## Returns the next value from `r` and advances its state.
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
  ## Returns the `JpegResult` and those `size` picture bytes.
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
  ## Decodes a stream whose peek is `jsOk`, into a buffer sized for `opts`.
  ## Returns the `JpegResult` and the picture bytes.
  let pk = peekJpeg(data)
  doAssert pk.status == jsOk, $pk.status
  result = decode(data, opts, outputSize(pk.info, opts))

proc maxDiff*(a, b: openArray[byte]): int =
  ## Returns the largest absolute sample difference. `a` and `b` must be the same length.
  doAssert a.len == b.len, "lengths " & $a.len & " and " & $b.len
  for i in 0 ..< a.len:
    result = max(result, abs(int(a[i]) - int(b[i])))

type Fix* = object ## One fixture row from `index.txt`.
  name*: string ## Name without `.jpg`.
  w*, h*, comps*: int ## Width and height in pixels, and the stored component count.
  colour*: string ## `grey`, `ycbcr`, `rgb`, `cmyk` or `ycck`.
  hasRgb*: bool ## Whether an RGB reference file is listed.

proc fixtures*(): seq[Fix] =
  ## Reads every fixture row from `index.txt`, in file order.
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
  ## Returns the `JpegColour` named by `s`. Any other name is `jcYcck`.
  case s
  of "grey": jcGrey
  of "ycbcr": jcYCbCr
  of "rgb": jcRgb
  of "cmyk": jcCmyk
  else: jcYcck

proc be16*(d: openArray[byte], p: int): int =
  ## Returns the unsigned 16-bit integer at `p`, big-endian.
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
  ## Returns a tuple of two streams: a tables-only stream with the DQT and DHT segments before
  ## the first SOS, and the image stream with the other segments and the rest of `d`.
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
  ## Returns `d` without header segments of `marker`. The scan data is kept.
  result = @[0xFF'u8, 0xD8]
  var last = 2
  for (m, s, e) in segments(d):
    if m != marker:
      result.add d[s ..< e]
    last = e
  result.add d[last ..< d.len]

proc headerSegment*(d: openArray[byte], marker: int): seq[byte] =
  ## Returns the first header segment of `marker`, marker bytes included.
  ## Asserts when `d` has none.
  for (m, s, e) in segments(d):
    if m == marker:
      return @d[s ..< e]
  doAssert false, "missing header segment " & toHex(marker, 2)

proc sofAt*(d: openArray[byte]): int =
  ## Returns the index of the first SOF0, SOF1 or SOF2 marker, or -1 when there is none.
  for (m, s, _) in segments(d):
    if m >= 0xC0 and m <= 0xC2:
      return s
  result = -1

proc sosAt*(d: openArray[byte]): int =
  ## Returns the index of the first SOS marker, or -1 when there is none.
  for (m, s, _) in segments(d):
    if m == 0xDA:
      return s
  result = -1

proc isProgressive*(name: string): bool =
  ## Returns whether `name` starts with `progressive` or `enc_prog`.
  name.startsWith("progressive") or name.startsWith("enc_prog")

type Scan* = object ## One scan, as indexes into the stream.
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
  ## Returns the header body of scan `n`, from the component count on.
  let sp = scanSpans(d)
  @d[sp[n].start + 4 ..< sp[n].hdrEnd]

proc upToScan*(d: openArray[byte], n: int): seq[byte] =
  ## The stream with only its first `n` scans, closed by an end of image.
  let sp = scanSpans(d)
  result = @d[0 ..< (if n < sp.len: sp[n].start else: sp[^1].stop)]
  result.add [0xFF'u8, 0xD9]

proc patched*(d: openArray[byte], at: int, v: byte): seq[byte] =
  ## Returns `d` with the byte at `at` replaced by `v`.
  result = @d
  result[at] = v

func marker*(code: int): seq[byte] =
  ## The two bytes of the marker `code`.
  @[0xFF'u8, byte(code)]

proc splitData*(data: openArray[byte]): seq[seq[byte]] =
  ## The intervals of the entropy-coded `data`, which ends at the first other marker.
  result = @[newSeq[byte]()]
  var p = 0
  while data[p] != 0xFF or data[p + 1] in {0'u8, 0xD0'u8 .. 0xD7'u8}:
    if data[p] == 0xFF and data[p + 1] != 0:
      result.add newSeq[byte]()
      p += 2
    else:
      result[^1].add data[p]
      inc p
