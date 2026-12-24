# Changelog

## Unreleased

- Added: `encodeJpeg(picture, dst, opts)` and `writeJpeg(path, picture, opts)` write a
  `JpegPicture`, taking its size and layout. For CMYK they use
  `JpegPicture.inverted` to preserve the ink amounts as interpreted when decoding.
- Added: `decodeJpeg(bytes)` and `decodeJpeg(bytes, opts)` decode bytes or a string
  into a `JpegPicture`, as `readJpeg` does for a file. `peekJpeg` takes a string.
- Added: `JpegPicture.output`, the layout of its pixels, and `ok` for a picture and
  for a `JpegStatus`.
- Read sequential JPEG frames from webcams and AVI that omit the standard Huffman
  tables. The decoder fills undefined DC and AC slots 0 and 1 from T.81 Annex K.
- **Changed:** `JpegOptions.output` defaults to `joRgb` for every call that takes
  options, where it was `joStored`. Write `JpegOptions(output: joStored)` for the
  components as stored. A program that sizes its own buffer needs three bytes a pixel
  for RGB now, also for grey and CMYK files: give `outputSize` and `decodeJpeg` the
  same options.
- **Changed:** `outputSize(info, output)` is gone. Write
  `outputSize(info, JpegOptions(output: output))`, or pass the options you decode with.
- **Changed:** `JpegOptions.maxSamples` defaults to 2^28, where it was 2^26, so
  photos of up to 89 megapixels open in RGB. A decode can take about 1 GiB; write
  `JpegOptions(maxSamples: 1 shl 26)` for the old limit.
- **Changed:** a scan with restart markers goes on after damage at the next one instead
  of ending there, by libjpeg's rule for damaged and missing markers. The scans behind a
  damaged one are read too, with or without restart markers. The filled MCUs can lie
  anywhere, and `JpegResult.mcus` counts the good ones.
- **Changed:** with `stride: 0` the pixels given to the encoder must be exactly
  width * height * channels long, else `jsBufferSize`. A longer buffer was
  accepted before; pass a view of it with `toOpenArray`.
- Write a JPEG file with `writeJpeg`. Encoding refusals leave the path untouched.
  File errors raise `IOError`, and a failed write can leave a partial file.
- Choose `colour: jcYcck` with CMYK input to write baseline or progressive
  YCCK, including abbreviated streams with shared tables.
- Set `JpegEncodeOptions.progressive` to write 8-bit progressive JPEG with
  libjpeg's default scan script and picture-specific Huffman tables per scan.
  Progressive images can share quantisation tables through `writeJpegTables`.
- Copy metadata from one JPEG to another with `copySegments` into
  `JpegEncodeOptions.segments`, and set its EXIF orientation with `setOrientation`.
- Set `JpegEncodeOptions.density` for JFIF resolution and build APP and comment
  segments in `JpegEncodeOptions.segments` with the metadata append routines.
  The encoder checks both fields before reading pixels or appending bytes.
- A bare `var opts: JpegOptions` or `var opts: JpegEncodeOptions` now fails to
  compile. Use `var opts = JpegOptions()` or `var opts = JpegEncodeOptions()`.
  Construct an object that holds options with `Holder()`, even if its options
  field has a default value.
- `peekJpeg` and `decodeJpeg` report JFIF and EXIF density, EXIF orientation,
  and ICC and XMP presence before the first scan. Use `pixelsPerInch` to get
  density in inches. The pixels are not turned: a caller that shows the picture
  must apply it. 1 is upright, 2..8 are the EXIF turns and mirrors, 5..8 swap
  width and height (and the density axes).
- Apply EXIF orientation with `orientPixels` or `upright`. The latter returns
  a `JpegPicture` whose orientation is reset to 1 after the turn.
- Read files with `readJpeg`, a byte limit, and RGB output by default. File access
  errors raise `IOError`. JPEG status and any partial pixels are returned together.
- Added full-size stored RGB and CMYK output with Adobe transform 0 in complete
  streams and configurable CMYK inversion.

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
