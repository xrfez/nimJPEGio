## Checks `decodeJpeg` into a `JpegPicture` against `readJpeg` and the buffer call,
## and that the short calls compile.
## Seen to fail with `output` not set by `decodeJpeg`, by `readJpeg` for a file
## over its byte limit, or by `upright`; the empty `pixels` of a refused picture
## only shortened to length 0; the partial pixels of a cut file dropped; `ok` of
## a picture or of a status made always true; the string overload of `decodeJpeg`
## or `peekJpeg` removed (does not compile).
## The ICC checks exercise omitted extraction, omitted preservation by `upright`
## and accepting ICC bytes from incomplete chunks or a refused decode.

import std/[assertions, os, tempfiles]
import nimJPEGio

const Data = currentSourcePath().parentDir / "data"

block sourceProfile:
  let
    path = Data / "meta" / "camera.jpg"
    contents = readFile(path)
    data = @(contents.toOpenArrayByte(0, contents.high))
    icc = readFile(Data / "meta" / "camera.icc")
    profile = @(icc.toOpenArrayByte(0, icc.high))
  for (source, picture) in [
    ("path", readJpeg(path)),
    ("bytes", decodeJpeg(data)),
    ("string", decodeJpeg(contents)),
  ]:
    doAssert picture.ok and picture.profile == profile, source & " lost the ICC profile"
    let turned = upright(picture)
    doAssert picture.orientation == 6 and turned.orientation == 1
    doAssert turned.profile == profile, "upright lost the ICC profile"

  let refused = decodeJpeg(data, JpegOptions(maxSamples: 1))
  doAssert refused.info.icc and refused.pixels.len == 0 and not refused.ok
  doAssert refused.profile.len == 0, "refused decode kept an ICC profile"
  doAssert readJpeg(path, maxBytes = 1).profile.len == 0

  var duplicate, incomplete = data
  for segment in jpegSegments(data):
    if segment.kind == jkIcc and data[segment.body.a] == 2:
      duplicate[segment.body.a] = 1
      incomplete[segment.whole.a + 1] = 0xE3 # The second chunk is no longer APP2.
  for (label, damaged) in [("incomplete", incomplete), ("duplicate", duplicate)]:
    var joined: seq[byte] = @[]
    doAssert readIccProfile(damaged, joined) == jsBadMetadata, label
    let picture = decodeJpeg(damaged)
    doAssert picture.ok and picture.info.icc, label
    doAssert picture.profile.len == 0, label & " ICC chunks kept a profile"
  doAssert readJpeg(Data / "jpeg" / "grey_7x5_q75.jpg").profile.len == 0

proc checkSame(a, b: JpegPicture, label: string) =
  doAssert a.status == b.status, label & " status"
  doAssert a.info == b.info, label & " info"
  doAssert a.width == b.width, label & " width"
  doAssert a.height == b.height, label & " height"
  doAssert a.channels == b.channels, label & " channels"
  doAssert a.orientation == b.orientation, label & " orientation"
  doAssert a.output == b.output, label & " output"
  doAssert a.pixels == b.pixels, label & " pixels"

proc bufferPicture(data: seq[byte], opts: JpegOptions): JpegPicture =
  ## The picture as a caller of the buffer call would assemble it.
  let header = peekJpeg(data, opts)
  var pixels = newSeq[byte](outputSize(header.info, opts))
  let decoded = decodeJpeg(data, pixels, opts)
  pixels.setLen(decoded.written)
  result = JpegPicture(
    status: decoded.status,
    info: decoded.info,
    orientation: decoded.info.orientation,
    output: opts.output,
    pixels: pixels,
  )
  if decoded.written > 0:
    result.width = outputWidth(decoded.info, opts.scale)
    result.height = outputHeight(decoded.info, opts.scale)
    result.channels = outputChannels(decoded.info, opts.output)

proc check(data: seq[byte], path: string, opts: JpegOptions, label: string) =
  # Not `cast[string]`: it has no closing zero, and on Windows writing a string reads
  # up to one, so bytes from behind the data reach the file.
  if data.len > 0:
    writeFile(path, data)
  else:
    writeFile(path, "") # the openArray overload fails on no bytes
  let picture = decodeJpeg(data, opts)
  checkSame(picture, bufferPicture(data, opts), label & " buffer call")
  checkSame(picture, readJpeg(path, opts), label & " readJpeg")
  checkSame(picture, decodeJpeg(readFile(path), opts), label & " string")

proc damaged(data: seq[byte]): seq[byte] =
  ## The data with a marker that does not belong there, three quarters in.
  result = data
  let at = data.len * 3 div 4
  result[at] = 0xFF
  result[at + 1] = 0xC0

block fixtures:
  let dir = createTempDir("tjpegpicture", "")
  defer:
    removeDir(dir)
  let path = dir / "input.jpg"
  var files, partial = 0
  for folder in ["jpeg", "meta"]:
    for file in walkFiles(Data / folder / "*.jpg"):
      inc files
      let data = cast[seq[byte]](readFile(file))
      let header = peekJpeg(data)
      for output in JpegOutput:
        if outputChannels(header.info, output) > 0:
          for scale in [jscFull, jscHalf]:
            let opts = JpegOptions(output: output, scale: scale)
            let label = file.extractFilename & " " & $output & " " & $scale
            check(data, path, opts, label)
            for length in [2, data.len div 2, data.len * 3 div 4, data.len - 2]:
              let cut = data[0 ..< length]
              check(cut, path, opts, label & " cut at " & $length)
              let picture = decodeJpeg(cut, opts)
              if not picture.ok and picture.pixels.len > 0:
                inc partial
            check(damaged(data), path, opts, label & " damaged")
  doAssert files > 0, "no fixtures"
  doAssert partial > 0, "no cut file gave pixels"

block withoutPicture:
  let dir = createTempDir("tjpegpicture", "")
  defer:
    removeDir(dir)
  let path = dir / "input.jpg"
  let grey = cast[seq[byte]](readFile(Data / "jpeg" / "grey_7x5_q75.jpg"))
  let none: seq[byte] = @[]
  # The quantisation tables become comments, so a scan is refused after the pixels exist.
  var noTable = grey
  for i in 0 ..< noTable.high:
    if noTable[i] == 0xFF and noTable[i + 1] == 0xDB:
      noTable[i + 1] = 0xFE
  for (label, data, opts, status) in [
    ("empty", none, JpegOptions(), jsNotJpeg),
    ("not a JPEG", @[1'u8, 2, 3], JpegOptions(), jsNotJpeg),
    ("too large", grey, JpegOptions(maxSamples: 34), jsTooLarge),
    ("no CMYK", grey, JpegOptions(output: joCmyk), jsBadColour),
    ("no table", noTable, JpegOptions(), jsMissingTable),
  ]:
    check(data, path, opts, label)
    let picture = decodeJpeg(data, opts)
    doAssert picture.status == status, label & ": " & $picture.status
    doAssert not picture.ok, label & " is ok"
    doAssert picture.output == opts.output, label & " output"
    doAssert picture.pixels.len == 0 and picture.pixels.capacity == 0,
      label & " holds pixels"
  let unread = readJpeg(path, JpegOptions(output: joRgba), maxBytes = 1)
  doAssert unread.status == jsTooLarge and unread.output == joRgba,
    "over the byte limit: " & $unread.status & " " & $unread.output

block outputAndOk:
  let path = Data / "jpeg" / "cmyk_32x24_q90.jpg"
  for output in [joStored, joRgba, joCmyk]:
    let picture = readJpeg(path, JpegOptions(output: output))
    doAssert picture.ok and picture.channels == 4, "four channels: " & $output
    doAssert picture.output == output, "output: " & $picture.output
  var turned = readJpeg(path, JpegOptions(output: joRgba))
  for orientation in [1, 6]:
    turned.orientation = orientation
    doAssert upright(turned).output == joRgba, "upright dropped the output"
  for status in JpegStatus:
    doAssert status.ok == (status == jsOk), "ok of " & $status
    doAssert JpegPicture(status: status).ok == (status == jsOk),
      "ok of a picture with " & $status

block guessedCalls:
  # Every overload, by position and by name, for each kind of input.
  let path = Data / "jpeg" / "grey_7x5_q75.jpg"
  let text = readFile(path)
  let data = cast[seq[byte]](text)
  let opts = JpegOptions(output: joGrey)
  var fixed: array[3, byte] = [0xFF'u8, 0xD8, 0xFF]
  var pixels = newSeq[byte](35)
  var dec: JpegDecoder
  let tables = JpegTables()

  doAssert readJpeg(path).ok
  doAssert decodeJpeg(readFile(path)).ok
  doAssert peekJpeg(readFile(path)).ok
  doAssert decodeJpeg(text).ok and decodeJpeg(text, opts).ok
  doAssert decodeJpeg(data = text, opts = opts).ok
  doAssert decodeJpeg(data).ok and decodeJpeg(data, opts).ok
  doAssert decodeJpeg(data = data, opts = opts).ok
  doAssert decodeJpeg(data.toOpenArray(0, data.high)).ok
  doAssert decodeJpeg(text.toOpenArrayByte(0, text.high), opts).ok
  doAssert not decodeJpeg(fixed).ok and not decodeJpeg(fixed, opts).ok
  doAssert not decodeJpeg(@[]).ok and not decodeJpeg(@[], opts).ok
  doAssert not decodeJpeg([]).ok and not decodeJpeg("").ok

  doAssert peekJpeg(text, opts).ok and peekJpeg(data = text, opts = opts).ok
  doAssert peekJpeg(data).ok and peekJpeg(data = data, opts = opts).ok
  doAssert not peekJpeg(fixed).ok and not peekJpeg(@[]).ok
  doAssert not peekJpeg("").ok

  doAssert decodeJpeg(data, pixels, opts).ok
  doAssert decodeJpeg(data = data, dst = pixels, opts = opts).ok
  doAssert decodeJpeg(data, tables, pixels, opts).ok
  doAssert decodeJpeg(data = data, tables = tables, dst = pixels, opts = opts).ok
  doAssert decodeJpeg(dec, data, pixels, opts).ok
  doAssert decodeJpeg(dec = dec, data = data, dst = pixels, opts = opts).ok
  doAssert decodeJpeg(dec, data, tables, pixels, opts).ok
  doAssert not decodeJpeg(@[], pixels).ok and not decodeJpeg(fixed, pixels).ok
