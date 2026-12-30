## Checks Markdown links, reachability from the index, README length, the API
## reference and the examples.
## Seen to fail after adding a link to a missing file or heading or adding an
## unlinked page.
## Seen to fail after editing the generated reference and misspelling `describe`.
## Removing the API comments for `MaxProgressiveScans`, `outputSize` and `readJpeg` leaves
## an empty entry and two with only a raises note. All three fail the comment check.
## Without `--raw`, the generated reference comparison fails.
## The copying example was also checked with its density swap, ICC segment and
## orientation update removed separately. Removing the `jsAbsent` table row
## fails the status coverage check.
## Seen to fail after removing one example's `import nimJPEGio`, marking all
## guide examples as fragments, and padding the README to 111 lines. A README
## with 110 newline-terminated lines passes after removing one final line ending.
## The README's preview.jpg differs from after.jpg when its program reads at full scale,
## leaves out `upright` or the quality, or gets before.jpg without the orientation tag.
## Marking the metadata example as a fragment fails the upright.jpg example check.
## Removing its density swap still fails the JFIF density check on the new page.
## The folder example fails its check when it matches `.jpg` in lower case only or
## copies the photos as they are.
## The large picture's example fails its check when it leaves its loop after the first part or
## writes the whole strip each time.
## The quarter-turn check fails when orientation 6 is mapped to 8.
## It also fails when one number of the page's quarter-turn row is changed, as 1 to 2 in
## the first column, when the row has seven tags, or when tags 5 to 8 keep the stored axes.
## It also fails when one number of the example's clockwise array is changed, as 7 to 1
## in the second slot, while the table stays.
## The batch check fails when the example without a `frames` folder prints a stack trace,
## seen with the batch example's `except OSError` removed.
## It also fails when that run does not exit 1, seen with its `quit` changed to `echo`.
## The metadata trailer check fails when the expected first picture includes the second JPEG.
## The batch check fails at full scale, with case-sensitive extensions, when directories are
## accepted, or when a truncated frame is reported with output dimensions.
## Removing the batch worker's empty-path stop leaves it waiting after the last frame.
## The uploads page fails when its example leaves out `upright` for either file or is
## marked as a fragment, or loses one of its refusals of a long, foreign, large, damaged
## or too heavy upload.
## Leaving the HEIC diagnostic out of uploads.md fails its documentation check.
## The PDF samples differ when the example applies EXIF or reverses samples with
## no inverted Decode array. Without APP14, the RGB sample check fails with both
## `opts.colour` assignments deleted or with `ord(space) == 3` in place of
## `colourTransform == 1`. The Adobe transform 2 sample check fails with
## `adobeTransform == 1` in place of `adobeTransform != 0`.
## The check of written CMYK ink fails when the default and `jiNo` exchange their `/Decode`,
## or when the encoder leaves out the Adobe marker for `jiNo`.
## Removing the peek, dictionary or decode check loses the refusal for an empty,
## mismatched or cut stream, respectively.
## The site page fails when its example leaves out `upright`, `progressive`, the check
## of the times, the check of the photo or the `except`.
## The missing photos check fails without `checkDir` or its error handler, or when
## the example creates `site` before checking `photos`.
## The Pixie page fails when its program is marked as a fragment.
## The upright check fails for each file of `UprightCopies` when its example writes the
## pixels as they are stored.
## Writing `bgra` instead of `turned` at reading.md:92 fails the upright check for copy.jpg.

import std/[assertions, os, osproc, sets, strutils, tables, times]
from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
import nimJPEGio
import ../tools/apidoc
from utils/jpegread import Dir, dropSegment, fixture, headerSegment, readBytes

const
  ReadmeLines = 110
  HeicRefusal = "not a JPEG stream: this is HEIC"
  PdfStreams = [
    ("grey", jlGrey, "\x2D\x4F"),
    ("rgb", jlRgb, "\x8E\x79\x80\x8E\x79\x80"),
    ("cmyk", jlCmyk, "\x03\x35\x67\x99\x03\x35\x67\x99"),
  ]
  UprightCopies = {
    "docs/guide/writing.md": "progressive.jpg",
    "docs/guide/writing.md": "out.jpg",
    "docs/guide/reading.md": "copy.jpg",
    "docs/guide/metadata.md": "with-profile.jpg",
    "docs/guide/pixie.md": "pixie.jpg",
  } ## pages and the full-size copies of `picture.jpg` that their examples write

type Place = enum
  text ## an ordinary line
  fence ## the line that opens or closes a code block
  code ## a line of a block that is no whole Nim example
  exampleStart ## the opening fence of a whole Nim example
  example ## a line of a whole Nim example

iterator places(page: string): (Place, string) =
  ## Each line of `page` with where it stands. A block opens with three or more backticks or
  ## tildes and closes with at least as many of the same; its first word is the language.
  var open = ""
  var inside = text
  for line in readFile(page).splitLines:
    let bare = line.strip
    var mark = ""
    if bare.startsWith("```") or bare.startsWith("~~~"):
      mark =
        bare[0].repeat(bare.len - bare.strip(trailing = false, chars = {bare[0]}).len)
    let info = bare[mark.len .. ^1].splitWhitespace
    if open.len == 0 and mark.len > 0:
      open = mark
      inside = if info.len == 1 and info[0].toLowerAscii == "nim": example else: code
      yield (if inside == example: (exampleStart, line)
      else: (fence, line))
    elif open.len > 0 and mark.startsWith(open) and info.len == 0:
      open = ""
      yield (fence, line)
    elif open.len > 0:
      yield (inside, line)
    else:
      yield (text, line)

proc links(page: string): seq[string] =
  ## Where the Markdown links of `page` lead, headings included, code blocks left out.
  for place, line in page.places:
    if place != text:
      continue
    var at = line.find("](")
    while at >= 0:
      let stop = line.find(')', at)
      if stop < 0:
        break
      let target = line[at + 2 ..< stop]
      if target.len > 0 and ":" notin target:
        result.add target
      at = line.find("](", stop)

proc headings(page: string): HashSet[string] =
  ## The names a repository page gives the headings of `page`: small letters, "-" for a space,
  ## other marks left out; the second of the same name ends in "-1".
  var seen: CountTable[string]
  for place, line in page.places:
    let title = line.strip(trailing = false, chars = {'#'})
    if place != text or title.len == line.len or not title.startsWith(" "):
      continue
    var name = ""
    for letter in title.strip.runes:
      if letter == Rune(' '):
        name.add '-'
      elif letter.isAlpha or letter.size > 1 or char(letter) in Digits + {'-', '_'}:
        name.add $letter.toLower
    result.incl(
      if seen[name] == 0:
        name
      else:
        name & "-" & $seen[name]
    )
    seen.inc name

proc examples(page: string): string =
  ## The page's examples as one program; "" without any.
  var blocks: seq[seq[string]]
  for place, line in page.places:
    case place
    of exampleStart:
      blocks.add @[]
    of example:
      blocks[^1].add line
    else:
      discard

  var imports, body: string
  for lines in blocks:
    doAssert "import nimJPEGio" in lines,
      page.extractFilename &
        " has an example that needs 'import nimJPEGio' on its own line"
    body.add "\nblock:\n  discard\n"
    for line in lines:
      if line.startsWith("import ") or line.startsWith("from "):
        imports.add line & "\n"
      else:
        body.add "  " & line & "\n"
  if body.len > 0:
    result = imports & body

proc makeTurnedPicture(source, path: string) =
  ## A photo as phones store it: on its side, with an EXIF orientation of 6.
  var segments: seq[byte] = @[]
  doAssert setOrientation(segments, 6) == jsOk
  doAssert replaceMetadata(source, path, segments) == jsOk

proc makePhonePhoto(path, profile: string) =
  ## A photo stored on its side, large enough that every reduced size shows which way
  ## it stands, with a colour profile and a comment that stands for private metadata.
  var pixels = newSeq[byte](64 * 40 * 3)
  for i, sample in pixels.mpairs:
    sample = byte(i mod 251)
  let icc = readFile(profile)
  var segments: seq[byte] = @[]
  doAssert setOrientation(segments, 6) == jsOk
  doAssert addIccProfile(segments, icc.toOpenArrayByte(0, icc.high)) == jsOk
  const comment = "where and when"
  doAssert addComment(segments, comment.toOpenArrayByte(0, comment.high)) == jsOk
  doAssert writeJpeg(path, pixels, 64, 40, JpegEncodeOptions(segments: segments)) == jsOk

proc checkNewCopy(source, copy: string, width, height: int) =
  ## `copy` is upright at `width` by `height` and takes only the profile from `source`.
  let
    original = readJpeg(source)
    written = readJpeg(copy)
    name = copy.extractFilename
  doAssert written.ok, name & " decode"
  doAssert (written.width, written.height) == (width, height), name & " is not upright"
  doAssert written.orientation == 0, name & " has EXIF"
  doAssert written.profile == original.profile, name & " lost the colour profile"
  doAssert "where and when" notin readFile(copy), name & " kept the comment"

proc claiming(photo: string, width, height: int): string =
  ## `photo` with another size in its frame header, so only the headers are true.
  result = photo
  for segment in jpegSegments(photo.toOpenArrayByte(0, photo.high)):
    if segment.marker == 0xC0:
      let at = segment.body.a + 1
      for i, value in [height, width]:
        result[at + 2 * i] = char(value shr 8)
        result[at + 2 * i + 1] = char(value and 255)

proc runExample(file, dir, cache: string, paths: seq[string]): (string, int) =
  ## Runs one page's program from `dir`, with its output and exit code.
  execCmdEx(
    quoteShellCommand(
      @[getCurrentCompilerExe(), "r", "--hints:off", "--warnings:off"] & paths &
        @["--nimcache:" & cache, file]
    ),
    workingDir = dir,
  )

proc checkRefusals(file, run, cache: string, paths: seq[string]) =
  ## Each upload the program must turn down, with the words it gives. It writes no file.
  let photo = readFile(run / "picture.jpg")
  var profiled: seq[byte] = @[]
  # Padded from a real profile: one that does not say "RGB " is left out of the copies.
  let icc = readFile(run / "profile.icc")
  var heavy = @(icc.toOpenArrayByte(0, icc.high))
  heavy.setLen(600_000)
  doAssert addIccProfile(profiled, heavy) == jsOk
  doAssert replaceMetadata(run / "picture.jpg", run / "heavy.jpg", profiled) == jsOk
  let refusals = {
    "the upload is too long": repeat('x', 16 * 1024 * 1024 + 1),
    "this is PNG": "\x89PNG\r\n\x1A\n",
    HeicRefusal: "\0\0\0\x14ftypheic\0\0\0\0heic",
    "too many megapixels": photo.claiming(5000, 5000),
    describe(jsTooLarge): photo.claiming(6000, 6000),
    describe(jsTruncated): photo[0 ..< photo.len - 40],
    describe(jsTooLarge): readFile(run / "heavy.jpg"),
  }
  removeFile(run / "photo.jpg")
  removeFile(run / "preview.jpg")
  for (words, body) in refusals:
    writeFile(run / "picture.jpg", body)
    let (output, code) = runExample(file, run, cache, paths)
    doAssert code != 0 and words in output, "no refusal '" & words & "': " & output
    doAssert not fileExists(run / "photo.jpg") and not fileExists(run / "preview.jpg"),
      "a refused upload was written: " & words

proc fillPdfStreams(run: string) =
  ## The grey stream has an EXIF turn. The CMYK stream has Adobe transform 0
  ## and stores inverted ink, the default for a complete CMYK stream.
  for (name, layout, pixels) in PdfStreams:
    var opts = JpegEncodeOptions(layout: layout, quality: 100)
    if layout == jlGrey:
      doAssert setOrientation(opts.segments, 8) == jsOk
    var jpeg: seq[byte] = @[]
    doAssert encodeJpeg(pixels.toOpenArrayByte(0, pixels.high), 2, 1, jpeg, opts) == jsOk
    writeFile(run / (name & ".jpg"), jpeg)

  # With JFIF in place of APP14, the default decoder would treat this RGB data as YCbCr.
  let rgb = dropSegment(fixture("rgb_33x17_q90"), 0xEE)
  let jfif = headerSegment(readBytes(run / "rgb.jpg"), 0xE0)
  writeFile(run / "rgb-no-app14.jpg", rgb[0 .. 1] & jfif & rgb[2 ..^ 1])
  copyFile(Dir / "ycck_32x24_q90.jpg", run / "ycck.jpg")

proc checkPdfSamples(file, run, cache: string, paths: seq[string]) =
  for (name, _, expected) in PdfStreams:
    doAssert readFile(run / (name & ".raw")) == expected,
      "wrong PDF samples for " & name

  for (name, reference) in [
    ("rgb-no-app14", "rgb_33x17_q90.rgb"), ("ycck", "ycck_32x24_q90.stored")
  ]:
    let actual = readFile(run / (name & ".raw"))
    let expected = readFile(Dir / reference)
    doAssert actual.len == expected.len, "wrong PDF sample count for " & name
    for i, sample in expected:
      doAssert abs(ord(actual[i]) - ord(sample)) <= 1, "wrong PDF samples for " & name

  let path = run / "grey.jpg"
  let grey = readFile(path)
  var cut = ""
  for segment in jpegSegments(grey.toOpenArrayByte(0, grey.high)):
    if segment.marker == 0xDA:
      cut = grey[0 .. segment.body.b]
  doAssert peekJpeg(cut).ok and decodeJpeg(cut).status == jsTruncated
  const mismatch =
    "PDF image dictionary disagrees with JPEG dimensions or component count"
  for (data, message) in [
    ("", describe(jsNotJpeg)),
    (grey.claiming(3, 1), mismatch),
    (readFile(run / "rgb.jpg"), mismatch),
    (cut, describe(jsTruncated)),
  ]:
    writeFile(path, data)
    let (output, code) = runExample(file, run, cache, paths)
    doAssert code != 0 and message in output,
      "no PDF refusal '" & message & "': " & output

proc checkPdfInk(dir: string) =
  ## The reference samples were decoded by Pillow, with its inversion undone.
  for (name, colour, inverted) in [
    ("cmyk_32x24_q90", jcCmyk, true),
    ("enc_cmyk_jfif_24x16", jcCmyk, false),
    ("ycck_32x24_q90", jcYcck, true),
  ]:
    let data = readFile(dir / (name & ".jpg"))
    var opts = JpegOptions(output: joCmyk)
    let picture = decodeJpeg(data, opts)
    doAssert picture.ok and picture.info.colour == colour, name & " colour model"
    doAssert picture.inverted == inverted, name & " ink convention"
    let expected = readFile(dir / (name & ".stored"))
    doAssert picture.pixels.len == expected.len, name & " sample count"
    for i, sample in expected:
      doAssert abs(int(picture.pixels[i]) - ord(sample)) <= 1, name & " CMYK samples"
    opts.inverted = if inverted: jiNo else: jiYes
    let override = decodeJpeg(data, opts)
    doAssert override.ok and override.inverted != inverted and
      override.pixels == picture.pixels, name & " changing the flag changed the samples"

proc checkWrittenPdfInk() =
  ## `jiNo` keeps the Adobe marker, so `peekJpeg` reports both files as inverted and only
  ## what is known of the file tells which needs the inverted `/Decode`.
  const ink = [byte 0, 40, 90, 200, 10, 60, 120, 255]
  for reverseDecode in [true, false]:
    var opts = JpegEncodeOptions(layout: jlCmyk, quality: 100)
    if not reverseDecode:
      opts.inverted = jiNo
    let name = "CMYK written with " & $opts.inverted
    var jpeg: seq[byte] = @[]
    doAssert encodeJpeg(ink, 2, 1, jpeg, opts) == jsOk
    doAssert peekJpeg(jpeg).info.inverted, name & " is not reported as inverted"
    let picture = decodeJpeg(jpeg, JpegOptions(output: joCmyk))
    doAssert picture.ok and picture.pixels.len == ink.len, name & " sample count"
    for i, sample in picture.pixels:
      let actual =
        if reverseDecode:
          255 - int(sample)
        else:
          int(sample)
      doAssert abs(actual - int(ink[i])) <= 2, name & " gives the wrong ink"

proc fillSite(run: string) =
  ## One photo to shrink, one with an old result, one with a new result, and two that
  ## cannot be shrunk: a damaged file and a directory.
  let photos = run / "photos"
  createDir(photos / "folder.jpg")
  createDir(run / "site")
  makePhonePhoto(photos / "beach.JPG", run / "profile.icc")
  writeFile(photos / "cut.jpeg", readFile(photos / "beach.JPG")[0 ..< 100])
  writeFile(photos / "notes.txt", "no picture")
  for (name, age) in [("old", -1), ("kept", 1)]:
    copyFile(photos / "beach.JPG", photos / name & ".jpg")
    for size in ["half", "quarter", "eighth"]:
      let target = run / "site" / name & "-" & size & ".jpg"
      writeFile(target, "earlier")
      setLastModificationTime(
        target,
        getLastModificationTime(photos / name & ".jpg") + initDuration(hours = age),
      )

proc checkSite(run, output: string) =
  var made: seq[string] = @[]
  for path in walkDirRec(run / "site", relative = true):
    made.add path
  var expected: seq[string] = @[]
  for (size, width, height) in [("half", 20, 32), ("quarter", 10, 16), ("eighth", 5, 8)]:
    for name in ["beach", "old"]:
      let copy = run / "site" / name & "-" & size & ".jpg"
      checkNewCopy(run / "photos" / "beach.JPG", copy, width, height)
      doAssert peekJpegFile(copy).info.progressive, name & " is not progressive"
    doAssert readFile(run / "site" / "kept-" & size & ".jpg") == "earlier",
      "a result newer than its photo was made again"
    for name in ["beach", "old", "kept"]:
      expected.add name & "-" & size & ".jpg"
  doAssert made.toHashSet == expected.toHashSet, "the site example made " & $made
  for name in ["cut.jpeg", "folder.jpg"]:
    doAssert name & ":" in output, "the site example did not name " & name

proc checkUpright(source, copy: string) =
  let expected = upright(readJpeg(source))
  let written = readJpeg(copy)
  doAssert expected.ok and written.ok, copy.extractFilename & " decode"
  doAssert (written.width, written.height) == (expected.width, expected.height),
    copy.extractFilename & " is not upright"
  # The copy is lossy, so the pixels differ by a few levels (at most 3 here);
  # stored order or a turn would differ by tens.
  var total = 0
  for i in 0 ..< written.pixels.len:
    total += abs(int(written.pixels[i]) - int(expected.pixels[i]))
  doAssert total <= 4 * written.pixels.len,
    copy.extractFilename & " pixels are not upright"

proc checkCopiedPicture(dir: string) =
  let
    path = dir / "upright.jpg"
    picture = readJpeg(path)
  doAssert picture.status == jsOk, "upright.jpg decode"
  doAssert picture.info.density == JpegDensity(x: 240, y: 300, unit: juInch),
    "upright.jpg JFIF density"
  doAssert picture.orientation == 1, "upright.jpg EXIF orientation"
  let
    jpeg = readFile(path)
    expected = readFile(dir / "profile.icc")
  var profile: seq[byte]
  doAssert readIccProfile(jpeg.toOpenArrayByte(0, jpeg.high), profile) == jsOk,
    "upright.jpg ICC profile"
  doAssert profile == @(expected.toOpenArrayByte(0, expected.high)),
    "upright.jpg ICC profile bytes"

proc fillPhotos(root, dir: string) =
  ## The folder that the metadata page's first example cleans.
  let camera = root / "tests/data/meta/camera.jpg"
  createDir(dir)
  copyFile(camera, dir / "beach.jpg")
  copyFile(camera, dir / "GARDEN.JPG")
  writeFile(dir / "cut.jpeg", readFile(camera)[0 ..< 100])
  writeFile(dir / "notes.txt", "no picture")

proc checkCleanedPhotos(dir: string) =
  var cleaned: seq[string] = @[]
  for path in walkDirRec(dir / "shared", relative = true):
    cleaned.add path
  doAssert cleaned.toHashSet == ["beach.jpg", "GARDEN.JPG"].toHashSet,
    "the folder example wrote " & $cleaned
  let original = readFile(dir / "photos" / "beach.jpg")
  var expected: seq[byte] = @[]
  doAssert stripMetadata(original.toOpenArrayByte(0, original.high), expected) == jsOk
  for name in cleaned:
    let photo = readFile(dir / "shared" / name)
    doAssert photo.len < original.len and
      expected == @(photo.toOpenArrayByte(0, photo.high)), name & " was not cleaned"

proc oriented(pixels: seq[byte], width, height, channels, orientation: int): seq[byte] =
  ## The pixels turned as EXIF `orientation` turns them. The comparison in the caller
  ## fails if `orientPixels` did not write them.
  result = newSeq[byte](pixels.len)
  discard orientPixels(pixels, width, height, channels, orientation, result)

proc clockwiseTurns(page: string): seq[int] =
  ## The tags of the quarter-turn row of `page`, for the tags 1 to 8 in order.
  for line in readFile(page).splitLines:
    if line.startsWith("| After a clockwise quarter turn |"):
      for cell in line.strip(chars = {'|', ' '}).split('|')[1 .. ^1]:
        result.add parseInt(cell.strip)

proc clockwiseExample(page: string): seq[int] =
  ## The tags of the example's `clockwise` array, in the order written.
  for place, line in page.places:
    if place == example:
      let bare = line.strip
      if bare.startsWith("const clockwise = ["):
        let open = bare.find('[')
        let close = bare.find(']', open)
        doAssert close > open, "the example's clockwise array is not closed"
        for cell in bare[open + 1 ..< close].split(','):
          result.add parseInt(cell.strip)

proc holdsQuarterTurns(
    pixels: seq[byte], width, height, channels: int, turns: seq[int], where: string
) =
  ## A clockwise turn of the picture shown for each tag shows the picture `turns` names.
  doAssert turns.len == 8, where & " has " & $turns.len & " tags"
  for tag in 1 .. 8:
    let (shownWidth, shownHeight) =
      if tag in 5 .. 8:
        (height, width)
      else:
        (width, height)
    let shown = oriented(pixels, width, height, channels, tag)
    doAssert oriented(shown, shownWidth, shownHeight, channels, 6) ==
      oriented(pixels, width, height, channels, turns[tag - 1]),
      where & " gives tag " & $turns[tag - 1] & " for tag " & $tag

proc checkQuarterTurn(dir, page: string) =
  let original = readJpeg(dir / "camera.jpg")
  let turned = readJpeg(dir / "turned.jpg")
  doAssert original.status == jsOk and turned.status == jsOk, "quarter-turn JPEG decode"
  doAssert turned.orientation == 3, "quarter-turn expected EXIF orientation 3"
  doAssert original.pixels == turned.pixels and original.profile == turned.profile,
    "quarter-turn changed stored pixels or ICC profile"
  let before = upright(original)
  let after = upright(turned)
  var expected = newSeq[byte](before.pixels.len)
  doAssert orientPixels(
    before.pixels, before.width, before.height, before.channels, 6, expected
  ) == jsOk
  doAssert after.width == before.height and after.height == before.width and
    after.pixels == expected, "quarter-turn display pixels"

  # The page's table and the example's own array: a clockwise turn of the picture
  # shown for each tag must show the picture of the tag they give.
  let (w, h, channels) = (original.width, original.height, original.channels)
  holdsQuarterTurns(
    original.pixels, w, h, channels, clockwiseTurns(page), "the quarter-turn row"
  )
  holdsQuarterTurns(
    original.pixels,
    w,
    h,
    channels,
    clockwiseExample(page),
    "the example's clockwise array",
  )

proc checkMetadataTrailer(plain, dir: string) =
  let first = readFile(plain)
  let second = readFile(dir / "camera.jpg")
  let withMpf = first[0 .. 1] & "\xFF\xE2\x00\x06MPF\0" & first[2 ..^ 1]
  let both = withMpf & second
  var mpfFound = false
  for segment in jpegSegments(both.toOpenArrayByte(0, both.high)):
    if segment.marker == 0xE2:
      mpfFound = both[segment.body] == "MPF\0"
  doAssert mpfFound, "synthetic MPF APP2"

  let path = dir / "two-pictures.jpg"
  let edited = dir / "first-picture.jpg"
  writeFile(path, both)
  doAssert stripMetadata(path, edited) == jsOk, "strip with MPF trailer status"
  doAssert readFile(edited) == first, "strip with MPF trailer kept extra bytes"
  doAssert replaceMetadata(path, edited, []) == jsOk, "replace with MPF trailer status"
  doAssert readFile(edited) == first, "replace with MPF trailer kept extra bytes"

proc makeLargePicture(path: string) =
  ## 90 by 200 pixels, more rows than the example reads at a time.
  var pixels = newSeq[byte](90 * 200 * 3)
  for i, sample in pixels.mpairs:
    sample = byte(i div 270 + i mod 50)
  doAssert writeJpeg(path, pixels, 90, 200) == jsOk

proc checkLargePicture(dir: string) =
  let whole = readJpeg(dir / "large.jpg")
  doAssert whole.ok
  let ppm = readFile(dir / "large.ppm")
  let head = "P6\n" & $whole.width & " " & $whole.height & "\n255\n"
  doAssert ppm.startsWith(head), "large.ppm has another header"
  doAssert ppm.toOpenArrayByte(head.len, ppm.high) == whole.pixels,
    "large.ppm has other pixels"

proc makeFrames(dir: string) =
  createDir(dir)
  createDir(dir / "directory.jpg")
  writeFile(dir / "notes.txt", "no picture")
  let pixels = newSeq[byte](32 * 16 * 3)
  let fullPath = dir / "full.jpg"
  doAssert writeJpeg(fullPath, pixels, 32, 16, JpegEncodeOptions(huffman: jhStandard)) ==
    jsOk
  let full = readFile(fullPath)
  var abbreviated = full[0 .. 1]
  var scanEnd = 2
  for segment in jpegSegments(full.toOpenArrayByte(0, full.high)):
    if segment.marker != 0xC4:
      abbreviated.add full[segment.whole]
    scanEnd = segment.whole.b + 1
  writeFile(dir / "cut.jpeg", full[0 ..< scanEnd])
  writeFile(dir / "CAMERA.JPG", abbreviated & full[scanEnd ..^ 1])

proc checkFrames(output: string) =
  let expected =
    [("full.jpg", "jsOk 8x4"), ("cut.jpeg", "jsTruncated"), ("CAMERA.JPG", "jsOk 8x4")]
  let lines = output.strip.splitLines
  doAssert lines.len == expected.len, "batch example reported " & $lines
  for (name, status) in expected:
    let report = "frames" / name & ": " & status
    doAssert report in lines, "missing batch status " & report & " in " & $lines

proc checkMissingFolder(file, dir, cache, folder: string, paths: seq[string]) =
  ## The example exits 1 and starts its error message with the folder name.
  createDir(dir)
  let (output, code) = runExample(file, dir, cache, paths)
  doAssert code == 1,
    "no " & folder & " folder should exit 1, got " & $code & ": " & output
  doAssert output.startsWith(folder & ": "),
    "no " & folder & " folder should print its message first: " & output

proc checkStatuses(page: string) =
  var statuses: set[JpegStatus]
  for place, line in page.places:
    if place == text and line.startsWith("| `js"):
      let name = line.split('|', maxsplit = 2)[1].strip(chars = {' ', '`'})
      for status in JpegStatus:
        if name == $status:
          statuses.incl status
  for status in JpegStatus:
    doAssert status in statuses, page.extractFilename & " has no row for " & $status

proc checkLinks(root: string, pages: seq[string]) =
  let index = root / "docs" / "index.md"
  for page in pages:
    for link in page.links:
      let parts = link.split('#')
      let target =
        if parts[0].len == 0:
          page
        else:
          page.parentDir / parts[0]
      doAssert fileExists(target) or dirExists(target),
        page.relativePath(root) & " links to " & link & ", which is not there"
      if parts.len == 2 and target.endsWith(".md"):
        doAssert parts[1] in target.headings,
          page.relativePath(root) & " links to " & link & ", a heading that is not there"

  var reached = [index].toHashSet
  var next = @[index]
  while next.len > 0:
    let page = next.pop
    for link in page.links:
      let target = normalizedPath(page.parentDir / link.split('#', maxsplit = 1)[0])
      if target.endsWith(".md") and fileExists(target) and
          not reached.containsOrIncl(target):
        next.add target
  for page in pages[1 .. ^1]:
    doAssert page in reached,
      page.relativePath(root) & " cannot be reached from docs/index.md"

  var readme = readFile(pages[0])
  readme.stripLineEnd()
  doAssert readme.countLines <= ReadmeLines,
    "README.md has over " & $ReadmeLines & " lines: move detail to docs/"
  doAssert "docs/index.md" in pages[0].links, "README.md does not lead to docs/index.md"

proc checkApiComments(api: string) =
  var missing: seq[string] = @[]
  for entry in api.split("\n### ")[1 .. ^1]:
    let prose =
      entry.split("\n```\n", maxsplit = 1)[^1].split("\n## ", maxsplit = 1)[0].strip
    let onlyEffects =
      '\n' notin prose and (prose == "Raises nothing." or prose.startsWith("Raises: "))
    if prose.len == 0 or onlyEffects:
      missing.add entry.split('\n', maxsplit = 1)[0]
  doAssert missing.len == 0,
    "docs/api.md has symbols without a doc comment: " & missing.join(", ")

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  var pages = @[root / "README.md"]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page

  checkLinks(root, pages)

  let api = readFile(root / "docs" / "api.md")
  checkApiComments(api)
  when not defined(windows): # the compiler words some effects by platform
    doAssert api == apiText(root), "docs/api.md is out of date: run `nim apidoc`"

  checkStatuses(root / "docs" / "limits.md")

  # The dependencies, as nim.cfg gives them.
  var paths = @["--path:" & root / "src"]
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      paths.add "--path:" & root / line["--path:".len .. ^1].strip(chars = {'"', ' '})

  let pictures = root / "docs" / "images"
  let metadataPage = root / "docs/guide/metadata.md"
  let largePage = root / "docs/guide/large-pictures.md"
  let batchPage = root / "docs/guide/many-pictures.md"
  let uploadsPage = root / "docs/guide/uploads.md"
  let pdfPage = root / "docs/guide/pdf.md"
  let sitePage = root / "docs/guide/site-build.md"
  let pixiePage = root / "docs/guide/pixie.md"
  let scratch = getTempDir() / "nimJPEGio-pages-" & $getCurrentProcessId()
  let plain = root / "tests/data/jpeg/grey_7x5_q75.jpg"
  createDir(scratch)
  defer:
    removeDir(scratch)
  for i, page in pages:
    let run = scratch / "run" & $i
    var program = page.examples
    if program.len == 0:
      doAssert page != metadataPage,
        "metadata.md has no whole examples to write upright.jpg"
      doAssert page != batchPage, "many-pictures.md has no whole batch example"
      doAssert page != uploadsPage, "uploads.md has no whole example"
      doAssert page != pdfPage, "pdf.md has no whole example"
      doAssert page != sitePage, "site-build.md has no whole example"
      doAssert page != pixiePage, "pixie.md has no whole example"
      continue
    createDir(run)
    makeTurnedPicture(plain, run / "picture.jpg")
    copyFile(root / "tests/data/meta/camera.icc", run / "profile.icc")
    copyFile(root / "tests/data/meta/camera.jpg", run / "camera.jpg")
    if page == pages[0]:
      makeTurnedPicture(pictures / "before.jpg", run / "photo.jpg")
    if page == metadataPage:
      fillPhotos(root, run / "photos")
    if page == largePage:
      makeLargePicture(run / "large.jpg")
    if page == batchPage:
      makeFrames(run / "frames")
    if page == uploadsPage:
      makePhonePhoto(run / "picture.jpg", run / "profile.icc")
    if page == pdfPage:
      fillPdfStreams(run)
      program.add """
  writeFile("rgb-no-app14.raw", samples(readFile("rgb-no-app14.jpg"), 33, 17, pdfRgb, 0))
  writeFile("ycck.raw", samples(readFile("ycck.jpg"), 32, 24, pdfCmyk, 0))
"""
    if page == sitePage:
      fillSite(run)
    let file = scratch / "page" & $i & ".nim"
    writeFile(file, program)
    let (output, code) = runExample(file, run, scratch / "cache" & $i, paths)
    doAssert code == 0,
      "the examples of " & page.relativePath(root) & " fail:\n" & output
    if page == pages[0]:
      doAssert readFile(run / "preview.jpg") == readFile(pictures / "after.jpg"),
        "the README preview differs from docs/images/after.jpg"
    for (name, copy) in UprightCopies:
      if page == root / name:
        checkUpright(run / "picture.jpg", run / copy)
    if page == metadataPage:
      checkCopiedPicture(run)
      checkCleanedPhotos(run)
      checkQuarterTurn(run, metadataPage)
      checkMetadataTrailer(plain, run)
    if page == largePage:
      checkLargePicture(run)
    if page == batchPage:
      checkFrames(output)
      checkMissingFolder(
        file, scratch / "no-frames", scratch / "cache" & $i, "frames", paths
      )
    if page == uploadsPage:
      doAssert HeicRefusal in readFile(page), "uploads.md omits the HEIC diagnostic"
      checkNewCopy(run / "picture.jpg", run / "photo.jpg", 40, 64)
      checkNewCopy(run / "picture.jpg", run / "preview.jpg", 10, 16)
      checkRefusals(file, run, scratch / "cache" & $i, paths)
    if page == pdfPage:
      checkPdfSamples(file, run, scratch / "cache" & $i, paths)
      checkPdfInk(root / "tests/data/jpeg")
      checkWrittenPdfInk()
    if page == sitePage:
      checkSite(run, output)
      let missingPhotos = scratch / "no-photos"
      checkMissingFolder(file, missingPhotos, scratch / "cache" & $i, "photos", paths)
      doAssert not dirExists(missingPhotos / "site"),
        "no photos folder should leave no site"
  doAssert examples(root / "README.md").len > 0, "README.md has no example"

when isMainModule:
  main()
