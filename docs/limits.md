# Limits, errors and common mistakes

## What it reads

- 8-bit sequential Huffman JPEG, baseline (SOF0) and extended (SOF1).
- Sequential frames with omitted standard Huffman tables, as found in webcams
  and AVI. An undefined DC or AC slot uses T.81 Annex K luminance for slot 0
  or chrominance for slot 1. Definitions in the image take precedence over
  caller tables, which take precedence over the defaults.
- 8-bit progressive Huffman JPEG (SOF2).
- One to four components with sampling factors from 1 to 4. Ratios that
  are not whole numbers decode by replication and were not compared with
  another decoder. At 1/2, 1/4 and 1/8 size, a component sampled 2x4 or 4x2 beside
  one sampled 1x1 gives slightly other samples than libjpeg; at full size they are
  the same.
- Grey, YCbCr, RGB, CMYK and YCCK. Output is RGB by default and can be grey,
  RGBA, BGR, BGRA, stored samples or, for four-component input, CMYK.
  See the [default input colour rule](api.md#jpegcolour).
- Two components, as in PDF images of two inks. No marker says what they mean, so
  `joStored` gives both samples of a pixel, `joGrey` gives the first component alone,
  and every other output, the default RGB too, is `jsBadColour`. `info` is complete
  then, so check for `components` 2 and decode again with one of those outputs.
  `upright` turns such pictures. The writer does not store them.
- Abbreviated image streams with tables read separately by `readJpegTables`.

## What it does not do

- JPEG 2000, JPEG XL and JPEG-LS need decoders for their own formats.
- Arithmetic, lossless and hierarchical JPEG, higher sample precision and
  DNL markers need a decoder that supports them. Use 8-bit Huffman JPEG
  that gives the height only in the frame header when you control the input.
- Colour conversion from CMYK to grey or RGB is approximate. For profile-based
  conversion, pass the source samples and `picture.profile` to a colour management
  library. `readIccProfile` also extracts the profile without decoding the pixels.
- Resizing to a size you name. A reduced decode only halves each side, to
  1/2, 1/4 or 1/8, rounded up. A 4000 by 3000 photo is 2000, 1000 or 500
  pixels wide, never 256. See [decode a thumbnail](guide/thumbnails.md).

## Editing metadata

`stripMetadata` and `replaceMetadata` work on files and on bytes in memory. They
check marker framing through the first EOI, including frame and scan header
lengths. A cut marker or segment returns `jsTruncated`. Success covers
framing only. Decoding can still fail on tables, selectors, scan order or
entropy data.

Both calls discard everything after the first end-of-image marker (EOI).
A stream that ends cleanly after a scan can omit EOI. Neither call adds it.
Fill before removed final segments goes too when no marker follows.
Without EOI, unmarked bytes stay in the copy while the stream is still in a
scan, where they are indistinguishable from scan data. After a metadata segment
has ended the scan they give `jsBadMarker`. To guarantee removal of a trailer,
reject images without EOI or decode the pixels and write a new JPEG.

The calls for bytes work independently of decode limits, with buffers for the edited JPEG
and preserved metadata. The appended JPEG is at most the size of the input plus
the supplied or generated replacement segments. `jsTooLarge` means that
appending the result would exceed the destination's representable length. A
failure leaves the destination unchanged.

### Editing files

The calls for files hold the source and the result in memory. Each may have at
most `maxBytes` bytes, 256 MiB by default, else the call returns `jsTooLarge`.
File errors raise `IOError` with the path. See [writing files](#writing-files)
for the destination rules.

## Writing files

`writeJpeg`, `writeJpegWithin`, `stripMetadata` and `replaceMetadata` prepare the JPEG in memory.
A refusal gives a status and leaves the target untouched.

For an ordinary file or an absent path, the calls write a new file beside the
target and rename it into place. The target's folder must be writable. A failed
replacement leaves the old file intact or the path absent. A process killed
while writing can leave a file named `.jpeg-*.tmp` there. The calls can leave
data unflushed if power is lost.

Picture writes can include the source ICC profile, up to 255 chunks of 65,519
profile bytes. Reading discards a joined profile shorter than 128 bytes.
A nonempty profile assigned to `picture.profile` needs a full header.
See [read and copy metadata](guide/metadata.md) for the colour space and override rules.

- A replacement keeps the old permission bits. A new file gets the usual ones.
  The replacement has its own owner, group, times, access control lists and
  extended attributes. A photo shared through its group may lose that sharing.
- Symbolic links stay in place. A replacement changes the file they point to.
  Other hard links to that file keep the old contents.
- A target that the program may not write to, such as a read-only file, raises
  `IOError` on every platform. Root may write to a read-only file on Linux and macOS.
- A directory raises `IOError`. On Windows, a file another program holds open
  can also raise `IOError` and stays as it was.
- On Windows a file that is a reparse point but neither a link nor a junction, such as a
  deduplicated file, raises `IOError` and stays untouched.
- Devices, pipes and paths that name open file descriptors are written directly.
  On POSIX this includes `/dev/stdout`, `/dev/stderr` and `/dev/fd/N`, and on
  Linux it also includes `/proc/self/fd/N` and `/proc/<pid>/fd/N`. Symbolic links
  to these paths work too. On POSIX, a named pipe that nobody reads makes the
  call wait in `open` until a reader comes. When standard output is redirected
  to a file, targeting `/dev/stdout` writes the JPEG into the file the caller
  still holds open. A failed direct write can leave part of the JPEG in
  the open file.

## What a status means

| Status | What happened | What to do |
| --- | --- | --- |
| `jsOk` | The operation succeeded. A sequential image with all scans intact or a progressive image with a complete script decodes to the same picture with or without the end-of-image marker (EOI). | For a progressive decode, inspect `info.incomplete` if you need every coefficient refined to its last bit. No status or field reports a missing EOI for a complete picture. If you require it, check that the output of `stripMetadata` ends in FF D9. |
| `jsDamaged` | Some of the coded scan data is invalid. | Fetch a clean copy. Use the partial pixels only if your application accepts them: see [partial pictures](#partial-pictures). |
| `jsTruncated` | The stream ended too soon, for example inside a scan or a segment in an image or tables-only stream. A progressive image cut between scans before its script is complete gives a full-size picture from the scans received, with `info.incomplete` set. A sequential one cut there has `info.incomplete` false, and only MCUs with all components count. | Read the remaining bytes or fetch a complete copy. |
| `jsNotJpeg` | The start-of-image marker is missing or the input is JPEG-LS. | Use `describe(picture)` or `describe(result)` to identify JPEG-LS, JPEG 2000, JPEG XL, PNG, GIF, WebP, HEIC, AVIF, TIFF (including BigTIFF), HTML or XML, or empty data. For unknown input, check the format and start offset. |
| `jsBadMarker` | A marker, segment length or segment order is invalid. | Check the stream boundaries or replace the damaged source. Give `readJpegTables` a tables-only stream, not an image. Give `addSegment` an APPn (0xE0..0xEF) or COM (0xFE) marker. |
| `jsBadFrame` | The frame header is invalid, for example due to zero width or duplicate component IDs. | Get a valid image stream. |
| `jsBadTable` | A quantisation or Huffman table is invalid, or a supplied quantisation table has 16-bit precision in a baseline encode. | Replace the damaged tables, or use progressive encoding for 16-bit quantisation tables. |
| `jsMissingTable` | A table required by a scan is undefined, or a caller's table set is incomplete for the encoder's stored colour model. | When decoding an abbreviated image, supply the matching shared tables. When writing with caller tables, give quantisation slot 0, and slot 1 for YCbCr or YCCK, with DC and AC Huffman tables for the same slots, or give no Huffman tables at all. |
| `jsBadScan` | A scan header or progressive scan order is invalid, or the scan limit was exceeded. | Raise `maxScans` only for a valid stream that exceeds your chosen limit. Otherwise replace the stream. |
| `jsNoScan` | The stream has a frame but no image scan. | Check that you have the whole image stream. |
| `jsNoFrame` | No frame header was found before the stream ended or a scan started. | Verify that the bytes are an image stream. Use `readJpegTables` for a tables-only stream. |
| `jsArithmetic` | The decoder found an arithmetic-coded frame or a DAC (Define Arithmetic Conditioning) marker before the picture was complete. | Use a decoder with arithmetic support or obtain a Huffman-coded copy. |
| `jsLossless` | The stream uses lossless JPEG coding. | Use a decoder that supports lossless JPEG. |
| `jsHierarchical` | The decoder found a differential frame or a DHP or EXP marker before the picture was complete. | Use a decoder that supports hierarchical JPEG. |
| `jsPrecision` | The sample precision is other than 8 bits. | Use a decoder that supports that precision. |
| `jsDnl` | The frame height is zero, or the decoder found a DNL (Define Number of Lines) marker before the picture was complete. A DNL marker can give this status even when the frame height is nonzero. | Use a decoder with DNL support or obtain a file that stores the height only in its frame header. |
| `jsComponents` | The frame has no components or more than four. | Obtain a copy with a supported component layout. |
| `jsBadSampling` | A sampling factor is outside 1 to 4. | Check the frame header or obtain a valid copy. |
| `jsTooLarge` | The image, workspace, file or metadata exceeds a size limit. A byte-limited write also returns this when the search reaches the quality floor and its JPEG exceeds `maxBytes`. | Check the relevant limit. For decoding, try a reduced scale if the source axes and block count fit. For file and metadata reading, check `maxBytes`. For writing, keep each side at most 65535 and shorten a metadata payload that is too long for its `add` call. To fit a byte limit, shrink the picture or lower the floor. If the profile or the segments alone reach it, set `picture.profile = @[]` on a `var` picture or pass fewer segments. |
| `jsBufferSize` | A caller-supplied buffer is too short (for `nextRows`: below one row), or tightly packed pixels for the encoder are longer than the picture. | Size decode output with `outputSize`. For encoding, set `layout` to what the pixels are and give exactly the picture, or set `stride`. For orientation, size both buffers for the full picture. |
| `jsBadColour` | The colour model or output is incompatible with the components, or the writer cannot encode the requested model. An image of two components gives this for every output but `joStored` and `joGrey`, and for every `JpegOptions.colour` but `jcDefault`. | Match the output or writer options to the input layout. When `info.components` is 2, decode with `joStored` or `joGrey`. |
| `jsBadSize` | Dimensions, stride, channel count or orientation are invalid for the operation. | Check the arguments to `encodeJpeg` or `orientPixels`, or the sizes of a `JpegPicture` you filled. When decoding, set `JpegOptions.stride` to at least the bytes of a row, or to 0. |
| `jsAbsent` | The requested metadata is absent. | Use a default if the metadata is optional. |
| `jsBadMetadata` | Metadata is invalid, incomplete, repeated or incompatible with the selected write options. | Validate the segments and density, or omit the metadata if it is optional. |
| `jsRowState` | `nextRows` was called before `startRows` or after it refused the picture, with `data` of another length, or with a buffer that shares memory with `data`. Nothing was written or lost. | Check the status of `startRows`. Pass the same `data` to every call and a buffer of its own. A picture that was started can go on with the next call. |
| `jsBadQuality` | `JpegEncodeOptions.quality` is 0, which options that were never set have (an element of a new array, or a function that never sets its result). Nothing was written. | Start the options with `JpegEncodeOptions()`, or set `quality` to 1 to 100. |

The decoder does not return `jsAbsent`, `jsBadMetadata` or `jsBadQuality`. An
exhaustive `case` on `JpegStatus` still needs branches for them.
A refused progressive scan can still leave pixels from earlier scans.
After the last scan of a complete picture, the decoder returns `jsOk` without
reading any following DNL, DAC, DHP or EXP marker.

## Partial pictures

A picture with status `jsDamaged` or `jsTruncated` and `written` above 0 is whole
in size, but only `mcus` of its `mcusTotal` MCUs are good. Each of the others is a guess
or is missing, and `status` is the first fault.

- A sequential scan goes on after a bad code, as libjpeg does, and shows what it then
  decodes: often the rest of the picture, in wrong colours or out of place. These MCUs
  are guesses. They do not count in `mcus`. With `JpegOptions.fillGuesses` they are not
  shown: each is treated as missing.
- An MCU that the data does not reach, or in which it ends, is missing. It holds
  `JpegOptions.fill`.
- A progressive scan stops at a bad code. The scans before it show the picture already;
  if there are none, the MCUs from there on are missing.
- Both go on at the next restart marker, and what is behind it is good again. So missing
  MCUs can lie anywhere.
- Restart markers are numbered 0 to 7 in turn. The number that is due means nothing was
  lost. One or two ahead of it, that many intervals were lost. One or two behind, the
  marker is passed over. Any other number counts as damaged, and the marker as the one
  that was due.
- The scan ends at any other marker, at the end of the data, and at a number that means
  an interval past the end of the scan.
- The decode then goes on with the next scan. It ends at a header that is refused.
  Damaged bytes that look like a marker are read as one: they can end the decode early
  or change a table or the restart interval for the scans that follow.
- An MCU is good once all its components are there, from one scan or several. In a
  progressive picture their DC is enough. Damage in the other scans costs detail and no
  MCU, but the scans that refine a lost block can give it wrong detail.

Set `fillGuesses` if a guess must never be shown as part of the picture; `status` and
`mcus` are the same with and without it. With it, in `joRgba` or `joBgra`, good MCUs have
alpha 255 and all others `fillAlpha`: that tells them apart unless `fillAlpha` is 255 too.
Without `fillGuesses`, guesses have alpha 255 too, and only the count tells that there are
some. Without alpha there is only the fill value, which decoded samples can equal.

An MCU counts as good when it decoded without a fault. Damage that still makes
valid codes gives wrong samples, and restart markers can put good data in the wrong
place. Both count as good. One damaged number misplaces at most one interval, and the
next markers put the rest right. Three missing markers in a row, a stray one, or several
damaged numbers close together can move everything after them.

Some damage passes unseen, with status `jsOk`. Bytes left over at the end of a scan or a
restart interval are not reported: they can come from damage, but whole pictures from
cameras and scanners have them too. A Huffman table with a DC symbol over 15 is a fault
only where a block uses that symbol.

## Limits you can set

| `JpegOptions` field | Default | Limit |
| --- | --- | --- |
| `maxWidth` | 65535 | Source width |
| `maxHeight` | 65535 | Source height |
| `maxSamples` | 2^28 | Scaled area times source components and scaled area times output channels |
| `maxSourceBlocks` | 2^22 | Padded source blocks at a reduced scale |
| `maxScans` | 100 | Progressive scans |

A sequential picture whose first scan holds every component is decoded
with one row of MCUs in memory, or two where `fancy` enlarges its chroma up and down. Beside
the input and the pixels, a 4:2:0 picture 6000 pixels wide then takes less than 0.5 MiB,
whatever its height. The limits count the whole picture all the same.
With `startRows` and `nextRows` the pixels need no more than the rows you ask for: see
[read a picture larger than memory](guide/large-pictures.md).

Progressive pictures, sequential ones of several scans, and a decode whose input and output
share memory hold the component planes of the whole picture, read by rows or not. At full
size these may use up to twice `maxSamples` bytes plus 4 MiB. Reduced decodes allocate
planes at the chosen scale with whole-MCU padding.
Progressive decodes also need 128 bytes per padded source block at every scale.
At reduced scales that store is capped at four times `maxSamples` bytes plus 8 MiB.

`maxSamples` counts samples, never the bytes that `JpegOptions.stride` leaves between
the rows. A buffer you size with `outputSize` and a stride can therefore be larger than
`maxSamples`. When the size does not fit an `int`, `outputSize` gives 0 and the decode
`jsBufferSize`.

A decoded `JpegPicture` can also hold the source ICC profile, up to the size a
[picture write includes](#writing-files), independently of `maxSamples`.
Writing it takes about twice that again: the segments and the output each hold
a copy, and spare buffer capacity costs extra.

The default `maxSamples` admits 89 megapixels in RGB or BGR, or 67 megapixels in
RGBA, BGRA or from a CMYK file. The default `maxSourceBlocks` admits 178 megapixels at
4:2:0 and 89 megapixels at 4:4:4, less a little for padding. A picture read by rows
counts whole too: raise `maxSamples` for a larger one.

### Limits for uploads

With the default limits, a progressive file of under 200 bytes can make
`readJpeg` or `decodeJpeg` take about 1 GiB of memory, the returned pixels included. A 32-bit
program can run out of memory there. A program that takes uploads should pass
`uploadLimits`, which is `JpegOptions()` with `maxSamples: 80_000_000`,
`maxSourceBlocks: 1_300_000` and `maxScans: 50`.
It admits grey and three-component pictures of up to 26,666,666 pixels read as RGB, and of
20,000,000 pixels from a CMYK or YCCK file or with four output channels. The same kind of
file then takes about 330 MiB, the returned pixels included. A larger picture gives
`jsTooLarge` at full size. At a reduced scale it is accepted while its blocks fit: if your
limit is in megapixels, compare it with the width times height that `peekJpeg` gives. A
progressive file with more scans gives `jsBadScan`; this library writes at most 18.
`uploadLimits` does not limit the bytes of a file: `maxBytes` stays at 256 MiB, so pass a
smaller one too.

To change another field, copy the constant:

```nim
import nimJPEGio

var opts = uploadLimits
opts.scale = jscEighth
let picture = readJpeg("picture.jpg", opts, maxBytes = 16 * 1024 * 1024)
echo describe(picture)
```

At reduced scales, entropy work still follows source block and scan counts.
Each progressive scan can visit up to `maxSourceBlocks` blocks. For untrusted
input, lower `maxSourceBlocks` and `maxScans` as well as `maxSamples`.

Progressive writing took about twice as long as baseline in the
[`encodeJpeg` example measurement](api.md#encodejpeg).
A 32-bit program gets `jsTooLarge` when writing progressive pictures over about
29 megapixels at 4:2:0.

## Common mistakes

| Mistake | Use instead |
| --- | --- |
| `var opts: JpegOptions` or `var opts: JpegEncodeOptions` without a value. | Start with `var opts = JpegOptions()` or `var opts = JpegEncodeOptions()` to get the declared defaults. The plain declaration does not compile. |
| Setting single fields of the `result` of a routine that returns `JpegOptions` or `JpegEncodeOptions`. The compiler only warns, and the other fields are zero. | Start with `result = JpegOptions()` or `result = JpegEncodeOptions()`. |
| Calling `pixels.setLen(width * height)` for RGB output. | Use `pixels.setLen(outputSize(header.info, opts))` after a successful peek with the same options. |
| Leaving `inverted: jiAuto` when decoding shared-table CMYK tiles whose samples are stored inverted. The tiles omit the Adobe marker. | Set `inverted: jiYes` for inverted data when converting to grey or RGB. Use `jiNo` for ink amounts. Match the source convention. |
| Giving `readJpegTables` only the quantisation half (DQT) of a file's shared tables. Sequential tiles are then read with the standard Huffman tables, which can give wrong pixels with `jsOk`. | Give both halves, DQT and DHT. |
| Decoding abbreviated YCCK tiles without naming the model. They have no Adobe marker, so they are read as plain CMYK. | Set `JpegOptions.colour` to `jcYcck`. |
| Displaying the pixels of `readJpeg` or `decodeJpeg(bytes)` directly and ignoring EXIF orientation. | Display `upright(picture)` with its returned dimensions. |
| Ending a loop over `nextRows` at the first status that is not `jsOk`. A damaged picture then lacks its last rows. | Go on until `written` is 0, and look at the status then. |
| Treating a nonempty pixel buffer as a complete picture after `jsTruncated`. | Check the status before accepting the pixels. If you allow partial output, flag it as partial. |
| Sharing one `JpegDecoder` across two threads. | Keep a separate `JpegDecoder` for each thread. |
