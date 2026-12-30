# Changelog

## Unreleased

### Change your code

- JPEG-LS now returns `jsNotJpeg`. Update code that expected `jsNoFrame` from
  the decoder or `jsBadMarker` from a metadata edit. `readIccProfile`,
  `copySegments` and `readJpegTables` used to accept such a file and now refuse it
  too, so its ICC profile is no longer handed out.
- JPEGs written from a `JpegPicture` can grow by the ICC profile and its APP2
  headers. Set `picture.profile = @[]` to omit the profile from the picture.
- Writing refuses `JpegEncodeOptions.quality` 0 with `jsBadQuality` and writes nothing. It
  is what options that were never set have, which until now gave a file at the worst
  quality. This holds for every call that takes the options, also with caller tables,
  which do not use the quality. For the worst quality, give 1.
- `JpegStatus` has a new last value, `jsBadQuality`. An exhaustive `case` over it without
  `else` no longer compiles. Add an `else`, or a branch for the new value. An array indexed
  by it needs one more entry.
- `JpegOptions.maxScans` and `MaxProgressiveScans` are 100, down from 500: a progressive
  file with more scans now gives `jsBadScan`. libjpeg's own script has 10 scans for YCbCr
  pictures and this library writes at most 18. To read such a file, give a higher `maxScans`.
- To replace an ordinary file, `writeJpeg` needs write permission in its folder.
  The replacement keeps the old permission bits and gets its own owner and access lists.
  Other hard links keep the old picture. A target the process may not write to
  raises `IOError`. Root may write to a read-only file on Linux and macOS.
- The file overloads of `stripMetadata` and `replaceMetadata` use the same target
  rules as `writeJpeg`. If your code relied on replacing read-only files, make them
  writable before editing their metadata.

### Reading and writing

- `encodeJpegWithin` and `writeJpegWithin` write within a byte limit at or above
  a quality floor and report the quality used.
- `peekJpegFile` reads a JPEG's size and metadata by path, with a limit on bytes
  read, without decoding pixels.
- Opt in to compositing RGBA and BGRA over a background when writing. Set
  `alpha: jaStraight` or `alpha: jaPremultiplied`. The background defaults to
  white, and the default `jaDiscard` preserves existing output.
- `JpegInfo.format` records the detected input format. Use `describe(picture)`
  or `describe(result)` to name recognized formats in refusals.
- `readJpeg` and `decodeJpeg` collect the ICC profile in `JpegPicture.profile`.
  `upright` keeps it, and `encodeJpeg` and `writeJpeg` carry it over if it fits
  the colours written.
  Caller-supplied ICC segments take precedence.
- A failed write or a killed program leaves the old file intact when `writeJpeg`
  replaces an ordinary file. It writes the new JPEG beside the target and renames
  it into place. Devices, pipes and paths that name open descriptors such as
  redirected `/dev/stdout` receive the bytes directly. A failed direct write can
  leave a partial JPEG. See [writing files](docs/limits.md#writing-files).
- `uploadLimits`, a constant `JpegOptions` for programs that take files from strangers:
  at full size 26,666,666 pixels of grey or three-component pictures read as RGB, and at any
  scale at most 50 scans. See [limits for uploads](docs/limits.md#limits-for-uploads).
- `JpegOptions.fillGuesses`, off by default, leaves out the guesses that a damaged
  sequential scan would show: those MCUs hold `fill` and `fillAlpha`. `status` and `mcus`
  do not change. See [partial pictures](docs/limits.md#partial-pictures).

## 0.6.0 (2026-12-25)

### Change your code

- `JpegStatus` has a new last value, `jsRowState`, which only `nextRows` gives. An exhaustive
  `case` over it without `else` no longer compiles ("not all cases are covered"). Add an
  `else`, or a branch for the new value. An array indexed by it needs one more entry.

### Reading and writing

- Read a picture a few rows at a time, for pixels that do not fit in memory: `startRows`
  reads the headers, and each `nextRows` writes as many whole rows as fit into your buffer.
  The rows, status and counts are those of `decodeJpeg`. A large sequential picture becomes a
  PPM file with a small fraction of the memory that `readJpeg` takes; a progressive file
  saves less. See [read a picture larger than memory](docs/guide/large-pictures.md).
- Write rows stored bottom-up, as in most Windows bitmaps, with
  `JpegEncodeOptions.bottomUp`. It works with every layout and `stride`. The calls that
  take a `JpegPicture` ignore it, as they do `stride`.
- Read into a window surface or a bitmap without a copy: `JpegOptions.stride` sets the
  bytes from one row of your buffer to the next, and `bottomUp` puts the last row first.
  With `nextRows`, `bottomUp` reverses the rows within each call, and the parts still come
  from the top. The bytes between the rows are never written. `outputSize` counts the stride,
  a stride below the bytes of a row is `jsBadSize`, and calls that give a `JpegPicture` ignore
  both options.
- Decoding takes far less memory beside the pixels: one or two rows of MCUs in place of the
  whole picture, for a sequential picture whose first scan holds every component. The pixels
  and results are the same. Progressive pictures, those of several scans, and a decode whose
  input and output share memory need what they needed before. A `decodeJpeg` of a sequential
  24-megapixel picture into your own buffer takes less memory than 0.5.0: 72.8 MiB in place
  of 107.4, in the [measured memory](docs/guide/large-pictures.md#measured-memory).

## 0.5.0 (2026-12-25)

### Change your code

- A sequential picture shows what follows a bad code, as libjpeg does, where the rest of
  the scan or restart interval was `JpegOptions.fill`. Such pixels are guesses with alpha
  255, so `fillAlpha` no longer marks everything that is not good. `JpegResult.status`
  and `mcus` are as before: when `mcus` is below `mcusTotal`, part of the picture is not
  to be trusted. What the data does not reach is still filled.
- A file of two components gives `jsBadColour` instead of `jsComponents`, with whole
  `info`, unless you ask for `joStored` or `joGrey`. `JpegInfo.colour` is `jcDefault`
  for it, which no accepted file gave before.
- An exhaustive `case` over `JpegOutput` or `JpegLayout` without `else` no longer
  compiles ("not all cases are covered"). Add an `else`, or branches for the new values:
  `joBgr` and `joBgra` in `JpegOutput`, `jlBgr` and `jlBgra` in `JpegLayout`. An array
  indexed by either needs two more entries.

### Reading and writing

- Read JPEGs of two components, which PDF files hold: `joStored` gives both samples of a
  pixel and `joGrey` the first component. `orientPixels` and `upright` turn pictures of
  two channels, and `stripMetadata` and `replaceMetadata` accept such files.
- Progressive pictures decode with fewer instructions than 0.4.0: 3.6% fewer in a plain
  `-d:release` build and 11% fewer with `-march=x86-64-v3` (4:2:0, gcc 12.2, counted with
  `nim count`). The samples are the same.
- Read BGR and BGRA with `joBgr` and `joBgra`, and write them with `jlBgr` and
  `jlBgra`.
- Added an `encodeJpeg` overload for writing tiles with the quantisation and Huffman
  tables already stored in a TIFF's JPEGTables tag.
- `stripMetadata` removes private tags and trailers from a JPEG while keeping JFIF and
  Adobe headers, the embedded ICC profile if complete, and the EXIF orientation if needed.
  `replaceMetadata` takes caller-supplied segments. Both copy the coded picture as it is,
  from file to file or from bytes to bytes. The file calls replace the target by a rename,
  so source and target can be the same photo.

## 0.4.0 (2026-12-24)

### Change your code

- `JpegOptions.output` defaults to `joRgb` for every call that takes options, where it
  was `joStored`. Write `JpegOptions(output: joStored)` for the components as stored. A
  program that sizes its own buffer needs three bytes a pixel for RGB now, also for grey
  and CMYK files: give `outputSize` and `decodeJpeg` the same options.
- `outputSize(info, output)` is gone. Write
  `outputSize(info, JpegOptions(output: output))`, or pass the options you decode with.
- A bare `var opts: JpegOptions` or `var opts: JpegEncodeOptions` no longer compiles. Use
  `var opts = JpegOptions()` or `var opts = JpegEncodeOptions()`. Construct an object that
  holds options with `Holder()`: if its options field has a default value,
  `var holder: Holder` still compiles, but every option is zero.
- With `stride: 0` the pixels given to the encoder must be exactly
  width * height * channels long, else `jsBufferSize`. A longer buffer was accepted
  before; pass a view of it with `toOpenArray`.
- `JpegOptions.maxSamples` defaults to 2^28, where it was 2^26, so photos of up to 89
  megapixels open in RGB. A decode can take about 1 GiB; write
  `JpegOptions(maxSamples: 1 shl 26)` for the old limit.
- A scan with restart markers goes on after damage at the next one instead of ending
  there, by libjpeg's rule for damaged and missing markers. The scans behind a damaged one
  are read too, with or without restart markers. The filled MCUs can lie anywhere, and
  `JpegResult.mcus` counts the good ones.
- A sequential scan that names a Huffman table nobody defined (slots 0 and 1) is read
  with the standard tables of T.81 Annex K, where it gave `jsMissingTable`. A tile whose
  own tables stand elsewhere, as in TIFF, can so give wrong pixels with `jsOk`: pass its
  `JpegTables` to the first decode, do not wait for `jsMissingTable`.
- `describe` says `jsTooLarge`, `jsBufferSize` and `jsBadSize` in other words. Compare the
  status, not the text.

### Reading

- `readJpeg` reads a file into a `JpegPicture`, with a byte limit. File access errors
  raise `IOError`. JPEG status and any partial pixels are returned together.
- `decodeJpeg(bytes)` and `decodeJpeg(bytes, opts)` do the same for bytes or a string.
  `peekJpeg` takes a string.
- `JpegPicture.output` is the layout of its pixels; `ok` answers for a picture and for a
  `JpegStatus`.
- `upright` turns a picture by its EXIF orientation and resets that to 1; `orientPixels`
  does it for your own buffer. A decode never turns the pixels: 1 is upright, 2..8 are
  the EXIF turns and mirrors, and 5..8 swap width and height (and the density axes).
- `peekJpeg` and `decodeJpeg` report JFIF and EXIF density, EXIF orientation, and whether
  ICC and XMP are there before the first scan. `pixelsPerInch` gives density in inches.
- Sequential frames from webcams and AVI that omit the standard Huffman tables are read.

### Writing

- `writeJpeg` writes a JPEG file. Encoding refusals leave the path untouched. File errors
  raise `IOError`, and a failed write can leave a partial file.
- `encodeJpeg(picture, dst, opts)` and `writeJpeg(path, picture, opts)` write a
  `JpegPicture`, taking its size and layout. For CMYK they use `JpegPicture.inverted` to
  preserve the ink amounts as interpreted when decoding.
- `JpegEncodeOptions.progressive` writes 8-bit progressive JPEG with libjpeg's default
  scan script and Huffman tables made for each scan. Progressive images can share
  quantisation tables through `writeJpegTables`.
- CMYK, stored RGB, and YCCK with `colour: jcYcck`, baseline or progressive, also as
  abbreviated streams with shared tables. Complete streams of stored RGB and CMYK say so
  with an Adobe marker, transform 0. `JpegEncodeOptions.inverted` chooses how the inks are
  stored.
- `JpegEncodeOptions.density` sets the JFIF resolution. `JpegEncodeOptions.segments` holds
  APP and comment segments, built with the metadata append routines, or copied from another
  JPEG with `copySegments`; `setOrientation` sets their EXIF orientation. The encoder
  checks both fields before reading pixels or appending bytes.

## 0.3.0 (2026-12-24)

- Build and test without installing Nim: a container in `contrib/devcontainer`.
- Inspect JPEG header segments with `jpegSegments`, which yields byte ranges in the
  input through the first scan header and identifies JFIF, Exif, XMP, extended XMP,
  ICC, Adobe and comment segments.
- Read an embedded ICC profile with `readIccProfile`.
- `JpegStatus` gains `jsAbsent` and `jsBadMetadata` at its end: an exhaustive `case`
  needs them. `describe(jsTooLarge)` now speaks of metadata too.
- Added `encodeJpeg` and a reusable `JpegEncoder` for baseline grey and YCbCr images,
  including RGBA input, row strides, chroma sampling and restart intervals.
  Huffman tables are optimised by default, with standard tables as an option.
- Added `writeJpegTables` and `sharedTables` for abbreviated image streams.
- Added `jsBadSize` for a nonpositive side or a stride shorter than a row.

## 0.2.0 (2026-12-24)

- Decode sequential and progressive JPEG at half, quarter or eighth resolution with
  `JpegOptions.scale`. Use the scaled size helpers to allocate the output and
  `maxSourceBlocks` to bound the number of padded source blocks in reduced decodes.
  Reduced decodes give libjpeg's samples; at one eighth, subsampled chroma is
  replicated even with `fancy` on.
- `peekJpeg` refuses (`jsTooLarge`) a picture whose full-size planes, padded to whole MCUs,
  exceed their limit. Before, it accepted it and the decode refused it.

## 0.1.1 (2026-12-23)

- `peekJpeg` reads on to the first scan header, so JFIF, Adobe and restart interval segments
  behind the frame header count and its `info` is what a decode reports. An accepted frame
  stays accepted when the data after it is cut or damaged.
- After a decode, `info` holds the facts of the first scan. Before, a segment between later
  scans could change `colour`, `adobe`, `jfif`, `inverted` and `restartInterval`.
- The source is split into modules. No name changed, and every decode gives the same bytes.

## 0.1.0 (2026-12-23)

First version: a JPEG reader.

- Reads 8-bit baseline, extended sequential and progressive Huffman JPEG with 1, 3 or 4
  components, into a buffer the caller owns: as stored, grey, RGB, RGBA or CMYK.
- Built for input that cannot be trusted: a decode raises nothing, stays within the limits
  set in `JpegOptions` and reports damage as a `JpegStatus`, with the picture decoded so far.
- Reads shared tables separately (`readJpegTables`), as TIFF files store them.

Not in this version: writing JPEG, metadata (EXIF, ICC profiles, XMP), arithmetic coding,
12 bits a sample, a height given by a DNL marker, and pictures of two components.
