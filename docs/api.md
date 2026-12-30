# nimJPEGio: the API

Everything `import nimJPEGio` gives you. Written by `nim apidoc` from the doc comments in `src/`.
For examples and other pages, see [index.md](index.md).

## nimJPEGio/decoder

### `pixelsPerInch`

```nim fragment
func pixelsPerInch(info: JpegInfo): JpegDensity
```

Uses JFIF density first, then EXIF, if both axes have a value and a physical
unit. Converts pixels per centimetre to pixels per inch. Returns zero
density if neither source gives both axes in a physical unit.

Raises nothing.

### `outputWidth`

```nim fragment
func outputWidth(info: JpegInfo; scale: JpegScale): int
```

Output width at `scale`, rounded up, or zero for a nonpositive source width.

Raises nothing.

### `outputHeight`

```nim fragment
func outputHeight(info: JpegInfo; scale: JpegScale): int
```

Output height at `scale`, rounded up, or zero for a nonpositive source height.

Raises nothing.

### `outputSize`

```nim fragment
func outputSize(info: JpegInfo; opts: JpegOptions): int
```

Bytes a buffer for the output at `opts.scale` must hold, or zero for an
invalid, impossible or unrepresentable size, or a stride below the bytes of a row.
With `opts.stride` that is one stride for each row but the last, and the bytes
of the last row. Use `peekJpeg` with `opts` to check decode limits.

Raises nothing.

### `peekJpeg`

```nim fragment
proc peekJpeg(data: openArray[byte]; opts: JpegOptions = JpegOptions()): JpegResult
```

Reads through the first scan header without decoding samples. Once the
frame and output options are accepted, the result is `jsOk` with the first
frame and the marker information read so far, even if the stream is cut or
a later segment is invalid or unsupported. The result includes density,
orientation, ICC and XMP presence, and the restart interval. `colour` and
`inverted` follow from the markers read, so on a cut stream they may differ
from a decode of the whole file. An accepted progressive frame sets
`info.progressive`. An unsupported first frame gives its own status.
A JPEG-LS stream returns `jsNotJpeg`.
Checks the frame, limits, output, colour model and stride of `opts` as
`decodeJpeg` into a buffer does, including the plane, source-block and
progressive memory limits.
A frame refused for its size still reports its claimed width, height and
component count. `info.format` is set even without a frame.

Raises nothing.

### `decodeJpeg`

```nim fragment
proc decodeJpeg(dec: var JpegDecoder; data: openArray[byte]; tables: JpegTables;
                dst: var openArray[byte]; opts: JpegOptions = JpegOptions()): JpegResult
```

Decodes the image stream `data`, using `tables` for any table the stream
does not define itself, into `dst` as interleaved 8-bit samples in the
layout `opts.output` at `opts.scale`. The rows are tightly packed from the top,
unless `opts.stride` sets their distance or `opts.bottomUp` puts the last row
first. The bytes between the rows and behind the last are never written. `dst` must
hold at least `outputSize(info, opts)` bytes (`jsBufferSize` otherwise), and a stride
must not be below the bytes of a row (`jsBadSize`). Neither refusal writes anything.

A picture that decodes only in part (`jsDamaged`, `jsTruncated`, or a scan
refused after earlier ones) is still written whole and is valid as a picture.
`result.mcus` of `result.mcusTotal` MCUs are good. Each of the others is a guess
or is missing. The first fault gives the status.

A sequential scan goes on after a bad code, as libjpeg does. The MCUs from there
to the next restart marker, or to the end of the scan, are guesses: they show what
the data then decodes to, often the picture in wrong colours or out of place. An
MCU that the data does not reach, or in which it ends, is missing: every colour
sample of it is `opts.fill`, and its alpha in RGBA or BGRA is `opts.fillAlpha`.
A progressive scan stops at a bad code, and MCUs whose DC it was to give are missing
from there on. Both go on at the next restart marker, so missing MCUs can lie
anywhere. The scans behind a damaged one are read too, up to a header that is refused.

With `opts.fillGuesses` a guess is filled like a missing MCU, so in RGBA and BGRA
an alpha other than 255 in `opts.fillAlpha` tells the good MCUs from the rest.
Without it nothing in the result tells the good MCUs from the guesses: there is only
the count, and both have alpha 255. Samples of either can equal the fill.
Good means decoded without a fault. Damage that still makes valid codes gives
wrong samples, and a damaged or missing restart marker can put good data in
the wrong place: both count as good. Data left over at the end of a scan or a
restart interval is not reported.
In a sequential picture the components of a good MCU at full size are exact. So
is its chroma, except samples whose upsampling filter reaches another MCU: they
take in the samples of a guess, and repeat the edge beside a missing one. In a
progressive stream an MCU is good once its DC is decoded, so it can be
coarse. A block that the damage or a cut falls inside keeps what earlier scans
gave it, but later scans that refine it can give it wrong detail.
`result.written` is 0 when no picture was started.

The result's `info.format` is set even without a frame. `info` reports
picture metadata at the first scan header, including density and EXIF
orientation. The decoder writes the pixels in the stored orientation.
Apply `orientPixels` to turn them for display. It needs tightly packed rows from
the top, so not a buffer read with `stride` or `bottomUp`.
`data` and `dst` may overlap. The result is the same, but the decode then needs
working memory for the whole picture. That they share memory is seen by its address
alone: do not pass two mappings of the same pages of a file. Otherwise a sequential
picture whose first scan holds every component needs working memory for one or two
rows of MCUs only.
For a picture whose pixels do not fit in memory, use `startRows` and `nextRows`.
`dec` retains its workspace between calls and allocates when a decode
needs more capacity, for example for a wider picture, for one of several scans or
for progressive coefficients, even when the picture size is unchanged.

Raises nothing.

### `decodeJpeg`

```nim fragment
proc decodeJpeg(dec: var JpegDecoder; data: openArray[byte];
                dst: var openArray[byte]; opts: JpegOptions = JpegOptions()): JpegResult
```

Decodes a whole JPEG file or stream that carries its own tables (a sequential
frame may leave out the standard Huffman tables, as webcams do), with the
memory of `dec`; see the overload with `tables`.

Raises nothing.

### `decodeJpeg`

```nim fragment
proc decodeJpeg(data: openArray[byte]; tables: JpegTables;
                dst: var openArray[byte]; opts: JpegOptions = JpegOptions()): JpegResult
```

Decodes the image stream `data` against `tables` with a decoder of its
own (see the overload taking a `JpegDecoder` for repeated decodes).

Raises nothing.

### `decodeJpeg`

```nim fragment
proc decodeJpeg(data: openArray[byte]; dst: var openArray[byte];
                opts: JpegOptions = JpegOptions()): JpegResult
```

Decodes a whole JPEG file or stream that carries its own tables (a sequential
frame may leave out the standard Huffman tables, as webcams do); see the
overload with `tables`.

Raises nothing.

## nimJPEGio/decoderstate

### `JpegDecoder`

```nim fragment
JpegDecoder = object
```

Reusable workspace for decoding pictures one after the other. It grows
when a decode needs more capacity, for example for a larger picture or a
progressive picture after decoding only baseline pictures. Use one per thread.

## nimJPEGio/encodeoptions

### `JpegLayout`

```nim fragment
JpegLayout = enum
  jlGrey,                   ## one grey sample
  jlRgb,                    ## red, green, blue
  jlRgba, ## Discards alpha and ignores the background unless `alpha` enables compositing.
           ## Samples are red, green, blue, alpha.
  jlCmyk,                   ## cyan, magenta, yellow, black ink amounts (0: no ink)
  jlBgr,                    ## blue, green, red
  jlBgra ## Discards alpha and ignores the background unless `alpha` enables compositing.
         ## Samples are blue, green, red, alpha.
```

Interleaved 8-bit samples, row after row.

### `JpegAlpha`

```nim fragment
JpegAlpha = enum
  jaDiscard,                ## Ignore the alpha sample.
  jaStraight, ## The colour is stored as if the pixel were opaque, as in PNG:
               ## half-transparent red is 255, 0, 0, 128.
               ## Weight each colour by alpha before adding the uncovered background.
  jaPremultiplied ## The colour is already multiplied by its alpha, as in Pixie:
                  ## half-transparent red is 128, 0, 0, 128.
                  ## Add the uncovered background to the weighted colour, capped at 255.
```

How to composite RGBA or BGRA input before encoding.

### `JpegSubsampling`

```nim fragment
JpegSubsampling = enum
  jss420,                   ## half width and half height
  jss422,                   ## half width and full height
  jss444                     ## full width and height
```

Chroma sampling of a written picture.

### `JpegHuffman`

```nim fragment
JpegHuffman = enum
  jhOptimised,              ## tables built from the picture's symbol counts
  jhStandard                 ## the standard tables from T.81 Annex K
```

Choice of Huffman tables for baseline encoding.

### `JpegEncodeOptions`

```nim fragment
JpegEncodeOptions {.requiresInit.} = object
  layout*: JpegLayout = jlRgb ## the input sample layout
  stride*: int = 0 ## bytes from one row to the next. 0: tightly packed, and the pixels must be
                   ## exactly the picture. Otherwise a longer buffer is allowed
  quality*: int = 75 ## libjpeg quality. Values below 0 count as 1 and values above 100 as 100.
                     ## 0 is what options that were never set have (an element of a new array,
                     ## say): every call that takes the options returns `jsBadQuality` for it.
  colour*: JpegColour = jcDefault ## With `jcDefault`, stores grey for `jlGrey`, YCbCr for RGB(A) and BGR(A),
                                  ## and CMYK for `jlCmyk`.
                                  ## `jcRgb` keeps RGB samples. Explicit `jcYcck` writes CMYK with subsampled
                                  ## colour for smaller files that print programs can read. For YCCK with
                                  ## `sharedTables`, set the reader's `JpegOptions.colour` to `jcYcck`.
                                  ## An incompatible model returns `jsBadColour`.
  subsampling*: JpegSubsampling = jss420 ## Sampling of Cb and Cr in YCbCr or YCCK. Y and K stay full size.
                                         ## Grey, stored RGB and plain CMYK ignore this option.
  huffman*: JpegHuffman = jhOptimised ## Huffman table choice for baseline images and tables streams. Ignored
                                      ## when encoding a progressive image or supplying caller tables.
  progressive*: bool = false ## Write libjpeg's default progressive scans. Without caller tables,
                             ## each coded scan defines its own Huffman tables, regardless of `huffman`.
                             ## Annex K tables lack the symbols for end-of-band runs.
  restartInterval*: int = 0  ## MCUs between restart markers, clamped to 0..65535 (0: none)
  sharedTables*: bool = false ## Omit APP markers, quantisation tables and any standard Huffman tables.
                              ## Picture-specific Huffman tables stay in the image.
  inverted*: JpegInverted = jiAuto ## CMYK and YCCK storage. `jiYes` uses 255 minus ink, `jiNo` uses ink
                                   ## amounts, and `jiAuto` inverts only when writing the Adobe marker.
                                   ## With `jiNo` in a complete stream or `jiYes` with `sharedTables`, pass the
                                   ## same value in the reader's `JpegOptions.inverted` to interpret the inks.
                                   ## The markers cannot signal those choices. Grey, RGB(A) and BGR(A) input ignore it.
  density*: JpegDensity = (x: 1.0, y: 1.0, unit: juNone) ## JFIF density, rounded to whole numbers. Both sides must be finite and
                                                         ## round to 1..65535, and the unit must be known. Stored RGB, CMYK, YCCK
                                                         ## and `sharedTables` require the default (unitless 1 by 1).
                                                         ## Store the density of RGB, CMYK and YCCK pictures in EXIF (`addExif`).
  segments*: seq[byte] = [] ## Complete APPn and COM segments in file order. Build directly in
                            ## `opts.segments` with `addSegment`, `addExif`, `addXmp`, `addIccProfile`
                            ## or `addComment`, or copy them with `copySegments`. Malformed segments,
                            ## JFIF and Adobe are refused.
                            ## ICC segments here take precedence over `picture.profile` on picture writes.
                            ## `sharedTables` requires an empty sequence.
  bottomUp*: bool = false ## The first row in the buffer is the bottom row of the picture, as in most
                          ## Windows bitmaps. Works with every layout and `stride`. The calls that
                          ## take a `JpegPicture` ignore it, as its rows run from the top down
  alpha*: JpegAlpha = jaDiscard ## Composite RGBA or BGRA over `background`, rounding to the nearest sample.
                                ## Other layouts ignore this option.
  background*: array[3, byte] = [255'u8, 255, 255] ## Ignored unless `alpha` enables compositing. Red, green, blue for either layout.
```

Encode settings. Start with `JpegEncodeOptions()` for RGB input at quality 75.

## nimJPEGio/encoder

### `JpegEncoder`

```nim fragment
JpegEncoder = object
```

Reusable workspace for one thread. It keeps about two bytes per stored
sample of the largest picture so far (chroma at its reduced size). After
growing for a larger picture it can hold up to twice that, and the old
store too while it grows; a fresh `JpegEncoder()` holds no spare.
Reset with `JpegEncoder()` to release storage.

### `encodeJpeg`

```nim fragment
proc encodeJpeg(enc: var JpegEncoder; pixels: openArray[byte];
                width, height: int; dst: var seq[byte];
                opts: JpegEncodeOptions = JpegEncodeOptions()): JpegStatus
```

Appends a JPEG from grey, RGB, RGBA, BGR, BGRA or CMYK rows.
With `jaStraight` or `jaPremultiplied`, RGBA and BGRA are composited over
`opts.background` before encoding. The default `jaDiscard` ignores both.
Stored RGB and CMYK use full-size components and Adobe transform 0 in
complete streams. CMYK input is ink amounts, with zero meaning no ink.
Explicit `colour: jcYcck` subsamples the colour and writes Adobe transform 2
in complete streams. By default both CMYK models use inverted ink when
the Adobe marker is present.
In 4:2:0, padding below the image repeats the last downsampled chroma row.
Baseline uses picture-specific Huffman tables by default. Use `jhStandard`
for the Annex K tables without a counting pass. With `progressive`, libjpeg's
default script counts and encodes each Huffman-coded scan separately, ignoring
`huffman` and reusing the same coefficient store. DC refinement writes raw
bits and needs no Huffman table. For a 200 × 150 RGB
checkerboard (3 × 5 pixel cells, quality 75, 4:2:0), progressive took 1.40 ms
and wrote 16,054 bytes. Optimised baseline took 0.81 ms and wrote 16,403 bytes.
Times are medians per image in a Linux x86-64 release build with workspace reuse.
With `sharedTables`, supply the decoder with the tables produced by
`writeJpegTables` from the same options. The tables depend only on quality,
whether the model uses chroma tables, and the Huffman choice. A different quality
gives wrong colours that no status reports. Progressive images carry their
Huffman tables and share quantisation tables. Restart markers stay in the image.
Complete streams write `opts.segments` after JFIF or Adobe and before the
quantisation tables. Grey and YCbCr write the rounded `opts.density` in JFIF.
Returns `jsBadMetadata` for invalid density or segment bytes, a nondefault
density with stored RGB, CMYK or YCCK, or metadata incompatible with `sharedTables`.
With `opts.stride` 0, `pixels` must hold exactly `width * height * channels`
bytes: a longer buffer is often a picture of another layout, which would be
written skewed. Pass part of a larger buffer as a view (`toOpenArray`). With
a stride, `pixels` needs at least the rows, and the last row in the buffer need not be
padded. With `opts.bottomUp` the bottom row of the picture comes first and its top row
last; the length stays the same.
All pixels are read before `dst` grows, so they may be a view of `dst`.
On failure `dst` is unchanged. Returns `jsBadQuality` for quality 0, before
any other check, `jsBadSize` for nonpositive sides
or a nonzero stride shorter than a row, `jsBufferSize` for input of the
wrong length (see above),
`jsTooLarge` for sides above 65535 or sizes that cannot fit in an int,
and `jsBadColour` for unsupported layouts or stored colour models.

Raises nothing.

### `encodeJpeg`

```nim fragment
proc encodeJpeg(pixels: openArray[byte]; width, height: int; dst: var seq[byte];
                opts: JpegEncodeOptions = JpegEncodeOptions()): JpegStatus
```

Appends a JPEG using a temporary workspace. The overload with
a `JpegEncoder` has the same input, aliasing and status rules.

Raises nothing.

### `encodeJpeg`

```nim fragment
proc encodeJpeg(enc: var JpegEncoder; pixels: openArray[byte];
                width, height: int; tables: JpegTables; dst: var seq[byte];
                opts: JpegEncodeOptions = JpegEncodeOptions()): JpegStatus
```

Appends an abbreviated image that uses quantisation tables from `tables`.
Supply the same tables when decoding. The image omits APP, COM and DQT
markers, and follows the shared-table rules for density and ink inversion.
The `quality`, `huffman` and `sharedTables` options do not affect this overload,
but quality 0 still returns `jsBadQuality`, as such options were never set.

The encoder uses the supplied Huffman tables and writes local definitions
for any table without a needed code. When no Huffman tables are supplied,
the image carries optimised tables. Progressive images also use local
definitions when given the standard Annex K set.

Returns `jsMissingTable` for undefined quantisation slots or an incomplete
set of Huffman tables for the stored model, and `jsBadTable` for invalid
tables or a 16-bit quantisation table in a baseline image. Cb and Cr use
slot 1 at any sampling. Other components use slot 0.
The ordinary overload's input, aliasing and other status rules apply.
On any failure `dst` is unchanged.

Raises nothing.

### `encodeJpeg`

```nim fragment
proc encodeJpeg(picture: JpegPicture; dst: var seq[byte];
                opts: JpegEncodeOptions = JpegEncodeOptions()): JpegStatus
```

Appends a JPEG of a picture from `readJpeg` or `decodeJpeg`. Its width,
height, `output` and `channels` say what `pixels` holds: `opts.layout`,
`opts.stride` and `opts.bottomUp` are not looked at, and the first row is the
top one. The other options act as in the call for a buffer of pixels.
A picture that is not `ok` but has all its pixels (a cut or damaged file) is
written like any other and gives `jsOk`, so check `picture.ok` first.
Decoded `joRgba` and `joBgra` pixels use straight alpha. With
`alpha: jaStraight`, missing pixels with alpha 0 take the background colour.
For `joCmyk`, `picture.inverted` sets the input ink convention and
`opts.inverted` controls how the new JPEG stores the inks.
Pass `upright(picture)` to keep the displayed orientation. Use `copySegments`
to explicitly copy metadata such as EXIF or XMP.
Writes `picture.profile` unless its colour space differs from that of the
pixels, as when a CMYK file is read as RGB. ICC segments in `opts.segments`
take precedence.
`sharedTables` omits the profile. To write without it, set `picture.profile = @[]`.
A nonempty profile assigned to the picture returns `jsBadMetadata` if shorter
than its header. A matching profile too large for 255 chunks returns `jsTooLarge`.
Writes single-component `joStored` pictures as grey and returns
`jsBadColour` for two to four stored components. Decode colour input as
RGB, RGBA, BGR, BGRA or CMYK to write it back.
On failure `dst` is unchanged. Returns `jsBadQuality` for quality 0, before
any other check, `jsBadSize` for nonpositive sides or
channels that do not fit `output`, `jsBufferSize` unless `pixels` holds
exactly `width * height * channels` bytes, and otherwise what the call for a
buffer of pixels returns.

Raises nothing.

### `writeJpegTables`

```nim fragment
proc writeJpegTables(opts: JpegEncodeOptions; dst: var seq[byte]): JpegStatus
```

Appends a tables-only stream for images encoded with `sharedTables`.
Quantisation tables are always shared. With `jhStandard` the stream
includes the Huffman tables too. YCbCr and YCCK use a second table slot.
The stream follows the Huffman choice in both encoding modes.
Applies the same density and segment rules as `encodeJpeg`. Valid metadata
options affect only image streams. Returns `jsBadQuality` for quality 0,
`jsBadColour` for unsupported
layouts or stored colour models and `jsBadMetadata` for refused metadata.
On failure `dst` is unchanged.

Raises nothing.

## nimJPEGio/files

### `readJpeg`

```nim fragment
proc readJpeg(path: string; opts = JpegOptions(); maxBytes = 1 shl 28): JpegPicture
```

Reads and decodes a JPEG file in its stored orientation. Raises `IOError`
if the file cannot be opened or read. The JPEG status accompanies the
pixels, including when a damaged scan gives a partial picture.
Input beyond `maxBytes`, or a negative limit, returns `jsTooLarge`.
The output is RGB unless `opts.output` says otherwise. The rows are tightly
packed from the top: `opts.stride` and `opts.bottomUp` are not looked at.
For `joCmyk`, `picture.inverted` records the ink convention resolved from
`opts.inverted` and the source markers.
File reads can block. While reading, the input buffer can use about twice
`maxBytes`. Process memory can briefly exceed that as the buffer moves.
A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
See `JpegPicture.profile` for the source ICC profile.

Raises: IOError.

### `peekJpegFile`

```nim fragment
proc peekJpegFile(path: string; opts = JpegOptions(); maxBytes = 1 shl 28): JpegResult
```

Reads a file's header without decoding pixels. Reads up to 64 KiB first,
then doubles the prefix until the first scan header, end of image, EOF or
a final refusal. Gives the same header and status as `peekJpeg` on the file's bytes,
with `jfUnknown` possible for other formats when `maxBytes` is below 64.
Returns `jsTooLarge` if the header cannot be settled within `maxBytes` bytes
or the limit is negative. The end of the file is not looked for at the limit
itself, so a file of exactly `maxBytes` bytes cut within its headers gives
`jsTooLarge`.
File reads can block. A file whose headers never end is read to `maxBytes`
and can take about three times that in memory. Use a small `maxBytes` for
files from strangers. Raises `IOError` naming `path` for file errors.

Raises: IOError.

## nimJPEGio/markers

### `readJpegTables`

```nim fragment
proc readJpegTables(data: openArray[byte]; tables: var JpegTables): JpegStatus
```

Reads a tables-only stream (SOI, DQT and DHT segments, EOI; as in a TIFF's
JPEGTables tag or a PDF's shared tables) into `tables`, which keeps what it
held before except the tables the stream defines again. APPn, COM and DRI
segments are skipped. A JPEG-LS stream returns `jsNotJpeg`. Other frame or
scan headers return `jsBadMarker`. After a failure `tables` is unspecified
and should be discarded.

Raises nothing.

## nimJPEGio/metacopy

### `stripMetadata`

```nim fragment
proc stripMetadata(srcPath, dstPath: string; maxBytes = 1 shl 28): JpegStatus
```

Strips a JPEG file using the same preservation rules as the byte overload.
The input and output each have a `maxBytes` limit. A negative limit
or excess size returns `jsTooLarge`. File errors raise `IOError`
and name the path. The source and destination can be the same file.
Uses the same destination rules as `writeJpeg`. An atomic rename installs
an ordinary file, keeps existing permission bits and follows symbolic links.
A new file gets the permissions `writeFile` would give it.
A failed replacement leaves the old file intact or the path absent.
A destination the process may not write to raises `IOError`. Devices, pipes
and paths naming open descriptors receive the bytes directly. A failed direct
write can leave a partial JPEG.

Raises: IOError.

### `replaceMetadata`

```nim fragment
proc replaceMetadata(srcPath, dstPath: string; segments: openArray[byte];
                     maxBytes = 1 shl 28): JpegStatus
```

Replaces a JPEG file's metadata using the same segment rules as the
byte overload. Shares the byte limit, destination rules and error
behavior of the file overload of `stripMetadata`.

Raises: IOError.

### `replaceMetadata`

```nim fragment
proc replaceMetadata(data: openArray[byte]; dst: var seq[byte];
                     segments: openArray[byte]): JpegStatus
```

Appends a JPEG with replaced metadata to `dst`; `data` and `segments` are
only read. Keeps JFIF and Adobe headers in place, trimming their tails and
clearing JFIF thumbnail dimensions.
Replaces all other APP and COM segments, even between scans. Inserts the
supplied complete APP and COM segments after the leading metadata, before
coding markers. `segments` may be empty and may not contain JFIF or Adobe.
Supply at most one ICC profile. Omit `jkIcc` from `copySegments` before
calling `addIccProfile`. Duplicate chunks can pass framing checks but make
`readIccProfile` return `jsBadMetadata`. Update or omit XMP if its orientation
disagrees with EXIF. `setOrientation` changes only EXIF.

Discards everything after the first end-of-image marker (EOI). A stream
ending cleanly in a scan can omit EOI. Unmarked bytes stay in the copy
while the stream is still in a scan. To ensure the trailer is gone,
reject images without EOI or decode the pixels and write a new JPEG.

Checks framing only. Tables, selectors, scan scripts and entropy may still
fail to decode. A missing SOI or a JPEG-LS stream returns `jsNotJpeg`.
Returns `jsBadMetadata` for invalid replacement segments
or short identified JFIF or Adobe headers, and `jsTooLarge` if the appended
result cannot fit in `dst`. Either input may be a view of `dst`. A failure
leaves `dst` unchanged.

Raises nothing.

### `stripMetadata`

```nim fragment
proc stripMetadata(data: openArray[byte]; dst: var seq[byte]): JpegStatus
```

Appends a JPEG with only JFIF and Adobe headers, a complete ICC profile and
a minimal EXIF segment for orientations 2 through 8. Orientation and ICC
come from before the first scan. Drops damaged ICC chunk sets and all other
metadata, including JFIF thumbnails. Discards bytes after the first
end-of-image marker (EOI). Without EOI, unmarked bytes stay while the
stream is still in a scan. To ensure the trailer is gone, reject images
without EOI or decode the pixels and write a new JPEG.
Shares the framing and destination rules of `replaceMetadata`.

Raises nothing.

## nimJPEGio/metadata

### `readIccProfile`

```nim fragment
proc readIccProfile(data: openArray[byte]; dst: var seq[byte];
                    maxBytes = 1 shl 24): JpegStatus
```

Appends the ICC profile of a JPEG stream to `dst`, its chunks joined in the
order of their numbers. Only the headers up to the first scan header are read,
and the profile's content is not checked. On any status but `jsOk`, `dst` is
unchanged. `data` must not be a view of `dst`.

Header validation precedes the size check. A malformed or repeated chunk
takes precedence over later framing errors, even after a complete set.
An end-of-image marker closes the headers, like a first scan header.
Framing errors matter only while chunks are incomplete or absent.
A JPEG-LS stream is refused even after a complete set of chunks.

- `jsNotJpeg`: no start-of-image marker, or a JPEG-LS stream.
- `jsAbsent`: the headers hold no profile.
- `jsBadMetadata`: a chunk is missing, repeated, too short for its number and
  count, numbered 0 or above the count, or disagrees about the count; or all
  chunks are there and hold no bytes.
- `jsTruncated`, `jsBadMarker`: the headers are cut or damaged before the
  profile is complete or while it is absent.
- `jsTooLarge`: the profile is longer than `maxBytes`. The default holds any
  profile a JPEG stream can carry.

Raises nothing.

### `copySegments`

```nim fragment
proc copySegments(data: openArray[byte]; segments: var seq[byte];
                  kinds = {jkExif, jkXmp, jkXmpExtended, jkIcc, jkComment};
                  maxBytes = 1 shl 24): JpegStatus
```

Appends the selected metadata segments byte for byte in file order, from
SOI up to the first scan header or EOI. Selection is limited to APPn
(0xE0..0xEF) and COM, including when `jkOther` is selected. MPF and C2PA
(`jkOther`) hold offsets into or a hash of the original file, which become
invalid in the new file.

Selecting `jkJfif` or `jkAdobe` returns `jsBadMetadata` first because the
encoder writes its own. A missing SOI or a JPEG-LS stream returns `jsNotJpeg`.
Cut or damaged headers return `jsTruncated` or `jsBadMarker`. Once the headers
are whole, `jsTooLarge` takes precedence over `jsOk` if the selected bytes
exceed `maxBytes` or the destination's representable length. A negative
limit refuses even an empty selection. Otherwise an empty selection
returns `jsOk` and appends zero bytes. The byte count includes framing.

On any failure, `segments` is unchanged. `data` must not be a view of `segments`.

Raises nothing.

## nimJPEGio/orient

### `orientPixels`

```nim fragment
proc orientPixels(src: openArray[byte];
                  width, height, channels, orientation: int;
                  dst: var openArray[byte]): JpegStatus
```

Copies a packed picture with 1 to 4 channels into `dst`; `src` is only read.
`src` and `dst` must not overlap. Orientations 0 and 1 copy the pixels in
order. Orientations 5..8 swap the axes.
Returns `jsBadSize` for nonpositive or overflowing dimensions, unsupported
channels or an orientation outside 0..8, and `jsBufferSize` if either
buffer is short. A refusal leaves `dst` untouched.

Raises nothing.

### `upright`

```nim fragment
func upright(picture: JpegPicture): JpegPicture
```

Returns the picture in display order with orientation 1. Orientations 5..8
swap its width and height. The status, ICC profile, ink convention and stored-axis
metadata stay intact.
Orientation 0 becomes 1 whatever the layout.
For orientations other than 0 and 1, returns the picture as supplied if
the layout is invalid or the picture lacks pixels required for the turn.

Raises nothing.

## nimJPEGio/picture

### `decodeJpeg`

```nim fragment
proc decodeJpeg(data: openArray[byte]; opts = JpegOptions()): JpegPicture
```

Decodes a whole JPEG file or stream that carries its own tables into new
pixels, in its stored orientation. The output is RGB unless `opts.output`
says otherwise. Never raises: check the picture with `ok`. A damaged or cut
stream can give a partial picture that is not `ok` but has pixels.
The rows are tightly packed from the top: `opts.stride` and `opts.bottomUp` are
not looked at.
A picture whose decode wrote nothing has an empty `pixels` that holds no memory.
See `JpegPicture.profile` for the source ICC profile.
For `joCmyk`, `picture.inverted` records the ink convention resolved from
`opts.inverted` and the source markers.
The pixels take at most `opts.maxSamples` bytes, and the decode needs working
memory beside them. Running out of memory ends the program: lower the limits in
`opts` for files from strangers.

Raises nothing.

### `decodeJpeg`

```nim fragment
proc decodeJpeg(data: string; opts = JpegOptions()): JpegPicture
```

Decodes the bytes held in a string, such as the result of `readFile`.
The string holds the file's bytes and is not copied. To decode by path, use
`readJpeg`. The rows are packed from the top as in the byte overload.
The ICC profile is collected as in the byte overload.
For `joCmyk`, `picture.inverted` records the ink convention as in the byte overload.

Raises nothing.

### `peekJpeg`

```nim fragment
proc peekJpeg(data: string; opts = JpegOptions()): JpegResult
```

Peeks at the file bytes held in a string, as the `openArray[byte]` overload does.
To peek by path, use `peekJpegFile`.

Raises nothing.

## nimJPEGio/rowreader

### `JpegRows`

```nim fragment
JpegRows = object
```

A picture that is read a few rows at a time, with `startRows` and `nextRows`. Declare it
with `var rows: JpegRows` and use it for one picture after the other. It keeps its
working memory between them, and no address of the input. To stop early, start the
next picture or drop the object. Use one per thread.

### `startRows`

```nim fragment
proc startRows(rows: var JpegRows; data: openArray[byte]; tables: JpegTables;
               opts: JpegOptions = JpegOptions()): JpegResult
```

Starts to read the image stream `data` by rows, using `tables` for any table the stream
does not define itself. A picture that `rows` was reading before is given up.

Reads the headers up to the first scan and takes the working memory, but decodes no
samples. With `jsOk` the rows will come: call `nextRows` until it writes nothing. The
result has `info`, `mcusTotal`, and 0 for `written` and `mcus`. Every other status is
a refusal, as `decodeJpeg` gives it, and `nextRows` then has no picture to read.

The limits in `opts` count the whole picture, however few rows are read at a time.
`maxSamples` refuses more than 89 megapixels in RGB until you raise it.
A sequential picture whose first scan holds every component takes working memory for
one or two rows of MCUs. A progressive picture, and one of several scans, takes it for
the whole picture, though not for its pixels.

Raises nothing.

### `startRows`

```nim fragment
proc startRows(rows: var JpegRows; data: openArray[byte];
               opts: JpegOptions = JpegOptions()): JpegResult
```

Starts to read a whole JPEG file or stream that carries its own tables; see the
overload with `tables`.

Raises nothing.

### `nextRows`

```nim fragment
proc nextRows(rows: var JpegRows; data: openArray[byte];
              dst: var openArray[byte]): JpegResult
```

Writes the next rows of the picture to `dst`, as many whole ones as fit, from the start
of `dst`. The rows of all calls together are those that `decodeJpeg` writes, from the
top of the picture down. `data` is the same bytes that `startRows` got. They may have
moved to another address in between.

`written` counts the bytes of the pixels in this call. 0 with any status but
`jsBufferSize` and `jsRowState` is the end of the picture, and so is every further call.
Damage does not end the rows: go by `written`, not by `ok`. `status` has the first fault
from the call on that finds it, and at the end what `decodeJpeg` gives. `mcus` counts
the good MCUs found so far. Some can lie in rows still to come.

The options given to `startRows` hold for every call. Their `stride` is the distance
between the rows in `dst`; the last row needs no padding behind it. With `bottomUp` the
rows of each call stand in reverse order: the uppermost row of the picture among them
comes last. The bytes between and behind the rows are never written.

Two statuses speak of the call and not of the picture. Nothing is then written or lost,
and the next call can go on:
- `jsBufferSize`: `dst` is too short for one row, and rows are left.
- `jsRowState`: `startRows` was not called or refused the picture, `data` has another
  length than it had there, or `dst` shares memory with `data`. Other bytes of the same
  length are not noticed. They give wrong samples, and no access out of bounds.

Raises nothing.

## nimJPEGio/segmentbuild

### `addSegment`

```nim fragment
proc addSegment(segments: var seq[byte]; marker: int; payload: openArray[byte]): JpegStatus
```

Appends one APPn (0xE0..0xEF) or COM (0xFE) segment to `segments`, which is
the only argument written to. Returns `jsBadMarker` for other markers and
`jsTooLarge` for payloads over 65,533 bytes. Leaves `segments` unchanged on
failure. `payload` must not be a view of `segments`.

Raises nothing.

### `addExif`

```nim fragment
proc addExif(segments: var seq[byte]; tiff: openArray[byte]): JpegStatus
```

Appends an APP1 segment with the Exif identifier followed by `tiff` to
`segments`, which is the only argument written to. Returns `jsTooLarge`
above 65,527 bytes and leaves `segments` unchanged.
`tiff` must not be a view of `segments`.

Raises nothing.

### `addXmp`

```nim fragment
proc addXmp(segments: var seq[byte]; packet: openArray[byte]): JpegStatus
```

Appends an APP1 segment with the XMP identifier followed by `packet` to
`segments`, which is the only argument written to. Returns `jsTooLarge`
above 65,502 bytes and leaves `segments` unchanged.
`packet` must not be a view of `segments`.

Raises nothing.

### `addIccProfile`

```nim fragment
proc addIccProfile(segments: var seq[byte]; profile: openArray[byte]): JpegStatus
```

Appends an ICC profile as consecutive APP2 segments to `segments`, which
is the only argument written to. Chunks hold at most 65,519 profile bytes
and are numbered from 1. Returns `jsBadMetadata` for an empty profile and
`jsTooLarge` above 255 chunks. Leaves `segments` unchanged on failure.
`profile` must not be a view of `segments`.

Raises nothing.

### `addComment`

```nim fragment
proc addComment(segments: var seq[byte]; text: openArray[byte]): JpegStatus
```

Appends one COM segment to `segments`, which is the only argument written
to. Returns `jsTooLarge` above 65,533 bytes and leaves `segments`
unchanged. `text` must not be a view of `segments`.

Raises nothing.

### `setOrientation`

```nim fragment
proc setOrientation(segments: var seq[byte]; orientation: int): JpegStatus
```

Sets EXIF orientation (1..8) in copied JPEG metadata. Patches the first
orientation tag in IFD0 of the first Exif segment when the entry is complete
and holds a single SHORT or LONG. The first tag counts even when unreadable
or duplicated. Setting 1 succeeds without a write if that tag is missing
or unreadable.
Without an Exif segment, setting 2..8 appends a minimal Exif segment.
Returns `jsBadMetadata` for invalid segments, an out-of-range value, or
setting 2..8 in an existing Exif segment without a writable orientation
entry. Any failure preserves `segments`.

After turning the pixels upright, set 1 for viewers that use EXIF.
EXIF's densities, pixel size and thumbnail still describe the unturned
picture. An XMP `tiff:Orientation` keeps its original value. A viewer that
uses it may turn the picture again.

Raises nothing.

## nimJPEGio/segmentwalk

### `jpegSegments`

```nim fragment
iterator jpegSegments(data: openArray[byte]): JpegSegment
```

Yields complete segments after SOI through the first scan header (0xDA).
The headers ended early if the iteration yields nothing or its last
marker is different from 0xDA. EOI ends iteration. Fill and stray bytes
between markers are skipped. TEM and restart markers have empty bodies.

Use `data.toOpenArray(s.body.a, s.body.b)` for a view of the body.
An empty body gives a zero-length view, including at the end of `data`.

Raises nothing.

## nimJPEGio/types

### `MaxProgressiveScans`

```nim fragment
MaxProgressiveScans = 100
```

The default limit on progressive scans. A scan beyond it returns `jsBadScan`.
The writer uses 6 scans for grey, 10 for YCbCr, 14 for RGB and 18 for
CMYK and YCCK.

### `JpegStatus`

```nim fragment
JpegStatus = enum
  jsOk,                     ## the operation succeeded
  jsDamaged, ## some of the scan data is invalid; `JpegResult.mcus` MCUs are good, and the
              ## others are guesses or filled
  jsTruncated,              ## the stream ends too soon, for example inside a scan or segment
  jsNotJpeg,                ## the data does not start with an SOI marker or is JPEG-LS
  jsBadMarker,              ## a marker, a segment length or an order of segments is invalid
  jsBadFrame,               ## the frame header is invalid (a zero width, duplicate ids, ...)
  jsBadTable,               ## a table is invalid or has 16-bit quantisation precision in a baseline encode
  jsMissingTable,           ## a required quantisation or Huffman table is undefined
  jsBadScan, ## a scan header names a missing or repeated component or too many blocks, or
              ## (progressive) breaks the scan script rules or is beyond the scan limit
  jsNoScan,                 ## the stream ends before any scan
  jsNoFrame,                ## the stream ends, or a scan starts, before a frame header
  jsArithmetic,             ## an arithmetic-coded frame or a DAC marker
  jsLossless,               ## lossless coding: not supported
  jsHierarchical,           ## a differential frame or a DHP or EXP marker
  jsPrecision,              ## a sample precision other than 8 bits
  jsDnl,                    ## a zero frame height or a DNL marker, even with a nonzero frame height
  jsComponents,             ## a component count other than 1 to 4
  jsBadSampling,            ## a sampling factor outside 1..4
  jsTooLarge, ## the frame exceeds a dimension, sample, block or workspace limit, or
               ## metadata or the file exceeds its byte limit
  jsBufferSize,             ## a caller's buffer is too small, or packed pixels are too long
  jsBadColour,              ## the stated colour model or output does not fit the components
  jsBadSize,                ## invalid picture dimensions, stride, channel count or orientation
  jsAbsent,                 ## the stream does not hold what was asked for
  jsBadMetadata,            ## the pieces of the metadata are missing, repeated or not valid
  jsRowState, ## `nextRows` was called without a picture from `startRows`, with `data` of another
               ## length, or with a buffer that shares memory with `data`
  jsBadQuality ## `JpegEncodeOptions.quality` is 0, as in options that were never set, so
               ## nothing is written
```

Outcome of a JPEG or metadata operation.

### `JpegSegmentKind`

```nim fragment
JpegSegmentKind = enum
  jkOther,                  ## Any marker outside the kinds below, including scan headers.
  jkJfif,                   ## An APP0 JFIF header.
  jkExif,                   ## An APP1 EXIF segment.
  jkXmp,                    ## An APP1 segment with standard XMP.
  jkXmpExtended,            ## An APP1 chunk of extended XMP.
  jkIcc,                    ## An APP2 chunk of an ICC profile.
  jkAdobe,                  ## An APP14 Adobe segment.
  jkComment                  ## A COM segment.
```

Kind of marker segment, identified by its marker and payload prefix.

### `JpegSegment`

```nim fragment
JpegSegment = object
  marker*: int               ## Marker code, such as 0xE1 for APP1 or 0xDA for a scan header.
  kind*: JpegSegmentKind     ## Kind determined from the marker and payload identifier.
  whole*: Slice[int]         ## From the marker's 0xFF through the last byte of the segment.
  body*: Slice[int]          ## Payload after the identifier, starting at the chunk number for ICC.
```

Where a marker segment lies in the caller's data.

### `JpegColour`

```nim fragment
JpegColour = enum
  jcDefault, ## As an option: use the default rule. In `JpegInfo`: no rule names a model, as with
              ## two components.
  jcGrey,                   ## one component
  jcYCbCr,                  ## three components, luma and two chroma
  jcRgb,                    ## three components, red green blue
  jcCmyk,                   ## four components, cyan magenta yellow black
  jcYcck                     ## four components, YCbCr of the CMY part and black
```

Colour model of the stored components.

When reading with `jcDefault`, only markers before the first scan count.
One component is grey and two have no inferred model. Four components are CMYK
with no Adobe marker or with Adobe transform 0, and YCCK with any other Adobe
transform; JFIF is ignored. Three components take the first rule that matches:

- JFIF: YCbCr.
- Adobe transform 0: RGB.
- Any other Adobe transform: YCbCr.
- Component IDs `R`, `G`, `B` in that order: RGB.
- Otherwise: YCbCr.

### `JpegInverted`

```nim fragment
JpegInverted = enum
  jiAuto,                   ## Decode or encode inverted CMYK when an Adobe marker is present.
  jiYes,                    ## the four components are stored as 255 minus the ink
  jiNo                       ## the four components are ink amounts
```

Storage convention for the four components of CMYK or YCCK.

### `JpegDensityUnit`

```nim fragment
JpegDensityUnit = enum
  juNone,                   ## The density ratio gives only the shape of a pixel.
  juInch,                   ## Pixels per inch.
  juCm,                     ## Pixels per centimetre.
  juUnknown                  ## A unit number the metadata format does not define.
```

Unit used for both density axes.

### `JpegDensity`

```nim fragment
JpegDensity = object
  x*, y*: float64            ## Zero if the value is unavailable.
  unit*: JpegDensityUnit     ## Unit shared by both axes.
```

Pixels per unit along the stored image axes.

### `JpegOutput`

```nim fragment
JpegOutput = enum
  joStored,                 ## the components as stored: 1 to 4 samples per pixel
  joGrey,                   ## one sample per pixel; of two components the first alone
  joRgb,                    ## red, green, blue
  joRgba,                   ## red, green, blue, alpha (255 or `fillAlpha` in filled MCUs)
  joCmyk, ## Four CMYK samples per pixel. Converts YCCK to CMYK and preserves the
           ## stored inversion convention. Use `joStored` for the stored components.
  joBgr,                    ## blue, green, red
  joBgra                     ## blue, green, red, alpha (255 or `fillAlpha` in filled MCUs)
```

Layout of the interleaved samples produced by decoding.

### `JpegScale`

```nim fragment
JpegScale = enum
  jscFull,                  ## Full size.
  jscHalf,                  ## One half.
  jscQuarter,               ## One quarter.
  jscEighth                  ## One eighth.
```

Reduction of each output axis, rounded up.

### `JpegOptions`

```nim fragment
JpegOptions {.requiresInit.} = object
  output*: JpegOutput = joRgb ## The layout of the output samples. `joStored` gives them as the file stores
                              ## them, without colour conversion.
  scale*: JpegScale = jscFull ## Output scale. Source axes still count against `maxWidth` and `maxHeight`.
                              ## At reduced scales, `maxSamples` counts scaled samples. Entropy work
                              ## follows the source block and scan counts. Lower `maxSourceBlocks` and
                              ## `maxScans` for untrusted input. Use `peekJpeg` with the same options to
                              ## check the reduced limits.
  colour*: JpegColour = jcDefault ## The colour model for decoding, or `jcDefault` for the rule under `JpegColour`.
  maxWidth*: int = 65535     ## frames wider than this are refused (`jsTooLarge`)
  maxHeight*: int = 65535    ## frames higher than this are refused
  maxSamples*: int = 268435456 ## Caps both output area times source components and output area times
                               ## output channels, never the padding of `stride`. The default admits 89
                               ## megapixels in RGB. At reduced scales, the area is scaled and entropy work
                               ## follows source block and scan counts. Lower `maxSourceBlocks` and `maxScans`
                               ## for untrusted input. Use `peekJpeg` with the same options to check the
                               ## reduced limits.
  maxSourceBlocks*: int = 4194304 ## Caps padded source blocks at reduced scales only. A scan may visit
                                  ## that many blocks regardless of `maxSamples`. For untrusted input,
                                  ## lower this and `maxScans` to limit entropy work, and use `peekJpeg`
                                  ## with the same options to check the reduced limits.
  fill*: byte = 0 ## the value of every colour sample of a missing MCU, one that was not decoded to
                  ## its end; an MCU that a sequential scan decodes behind a bad code is a guess, which
                  ## is shown unless `fillGuesses` is set
  fillAlpha*: byte = 0 ## the alpha of a missing MCU in RGBA or BGRA (0: transparent); a guess that is
                       ## shown has 255
  inverted*: JpegInverted = jiAuto ## whether four-component samples are stored inverted
  fancy*: bool = true ## triangle upsampling where it applies; false: replication. At `jscEighth`
                      ## subsampled chroma is replicated either way, as libjpeg does.
  maxScans*: int = 100       ## most scans of a progressive stream (`jsBadScan` beyond)
  stride*: int = 0 ## Bytes from one row of the caller's buffer to the next. 0: tightly packed. Less
                   ## than the bytes of a row is `jsBadSize`. The bytes between the rows are not
                   ## written, and the last row needs none behind it. Calls that give a
                   ## `JpegPicture` ignore this.
  bottomUp*: bool = false ## The first row of the caller's buffer is the bottom row of the picture. Calls
                          ## that give a `JpegPicture` ignore this.
  fillGuesses*: bool = false ## Treats every MCU that would be a guess as missing: it holds `fill`, and
                             ## `fillAlpha` in RGBA or BGRA, and smooth enlarging takes no samples from its
                             ## guessed blocks. `status` and `mcus` are the same either way. A progressive
                             ## picture has no guesses.
```

Decode settings and limits. Start with `JpegOptions()`, including when assigning `result`.

### `JpegExifState`

```nim fragment
JpegExifState = enum
  jeNone,                   ## No EXIF segment before the first scan.
  jeRead, ## IFD0 read successfully. Unstated numeric values are zero. The unit
           ## defaults to inch when the directory count is readable and there is no
           ## complete unit entry.
  jeDamaged ## Broken directory or value. Readable facts are still reported. If the
            ## directory count itself is cut short, the unit is `juNone`. The first
            ## complete unit entry decides the unit, even when wrong: ResolutionUnit
            ## as LONG leaves `juNone`.
```

State of the first EXIF header before the first scan.

### `JpegFormat`

```nim fragment
JpegFormat = enum
  jfUnknown = "unknown", jfJpeg = "JPEG", jfJpegLs = "JPEG-LS",
  jfJpeg2000 = "JPEG 2000", jfJpegXl = "JPEG XL", jfPng = "PNG", jfGif = "GIF",
  jfWebp = "WebP", jfHeic = "HEIC", jfAvif = "AVIF", jfTiff = "TIFF",
  jfHtml = "HTML or XML", jfEmpty = "empty"
```

Format identified from the input. `$` gives its name for a message.

### `JpegInfo`

```nim fragment
JpegInfo = object
  width*, height*: int       ## the source picture's size in pixels
  components*: int           ## 1 to 4. Nothing says what two mean, so only `joStored` and `joGrey` read them
  precision*: int            ## bits per sample (8)
  hSamp*, vSamp*: array[4, int] ## sampling factors per component (first `components` used)
  ids*: array[4, int]        ## component identifiers as in the frame header
  progressive*: bool         ## the frame is progressive (SOF2)
  incomplete*: bool ## progressive, set by a decode: the script ended before every
                    ## coefficient reached its last bit (a coarser picture)
  jfif*: bool                ## a JFIF segment was seen before the first scan
  adobe*: bool               ## an Adobe APP14 segment was seen before the first scan
  adobeTransform*: int       ## its transform byte (0 when `adobe` is false)
  inverted*: bool            ## the marker convention assumes inverted samples (four components with Adobe)
  colour*: JpegColour ## The model inferred by the rule under `JpegColour`, even when an option
                      ## overrides it. For two components this field is `jcDefault`.
  restartInterval*: int ## MCUs between restart markers in force at the first scan (0: none); a later
                        ## change governs the scans after it and is not reported
  density*: JpegDensity      ## Density from the last JFIF header before the first scan.
  exif*: JpegExifState       ## State of the first EXIF header before the first scan.
  exifDensity*: JpegDensity ## Density from that EXIF header. If the directory count is readable and
                            ## there is no complete unit entry, the unit defaults to inch. The first
                            ## whole unit entry decides the unit, even when wrong: ResolutionUnit as
                            ## LONG leaves `juNone`. `pixelsPerInch` passes over an EXIF density
                            ## without a physical unit. If the count itself is cut short, the unit is
                            ## `juNone`.
  orientation*: int ## EXIF orientation (1..8), or zero if unavailable or invalid.
                    ## Decoding leaves pixels in stored order. Use `orientPixels` or `upright`
                    ## to apply this value. 1 is upright, 2..8 are the EXIF turns and mirrors,
                    ## and 5..8 swap width and height (and the density axes).
  icc*: bool                 ## An ICC segment was seen before the first scan.
  xmp*: bool                 ## A standard or extended XMP segment was seen before the first scan.
  format*: JpegFormat        ## Set even without a frame. `jfUnknown` means no recognized format or no inspection.
```

What the headers say about the picture. Damage within metadata payloads
leaves decode status and pixels unchanged when segment lengths are valid
and the JFIF and Adobe markers that guide colour interpretation are intact.

### `JpegResult`

```nim fragment
JpegResult = object
  status*: JpegStatus        ## the first fault, or no problem; `describe` words it
  info*: JpegInfo            ## includes the format even before a frame header is read
  written*: int ## bytes of the picture that this call put in the buffer (0: the buffer was not
                ## touched). The bytes that `JpegOptions.stride` leaves between the rows are not in it
  mcus*: int ## MCUs decoded without a fault, wherever they are in the picture. Those shown
             ## behind a bad code do not count, up to the next restart marker. After damage the
             ## good ones need not be the first, and the result does not say which they are.
  mcusTotal*: int            ## MCUs in the picture
```

The outcome of a peek or a decode.

### `JpegPicture`

```nim fragment
JpegPicture = object
  status*: JpegStatus        ## outcome, including input limits and partial decoding
  info*: JpegInfo            ## source metadata, including after `upright`
  width*, height*, channels*: int ## dimensions and channels of `pixels`
  orientation*: int ## turn still to apply (1: upright, 0: unavailable). A refused picture
                    ## (no pixels, 0 x 0) can still carry 2..8 from the file, and `upright`
                    ## leaves it as it is.
  output*: JpegOutput        ## layout of `pixels`, as asked for in the options
  inverted*: bool ## True when `joCmyk` pixels are 255 minus ink, as determined by the
                  ## decode options and source markers. False: they are ink amounts, 0 for no
                  ## ink. Always false for the other outputs.
  pixels*: seq[byte]         ## interleaved samples in packed rows, empty without a picture
  profile*: seq[byte] ## Source ICC profile, empty if the chunks are missing or damaged, contain
                      ## fewer than 128 bytes, or the decode wrote no pixels.
                      ## Set `picture.profile = @[]` to omit it when writing the picture.
```

Decoded pixels and their source metadata.

### `JpegTables`

```nim fragment
JpegTables = object
```

Quantisation and Huffman tables, read from a tables-only stream or
carried over from earlier. A default value holds no table.
Image definitions override caller tables. Sequential scans use the T.81
Annex K luminance (slot 0) and chrominance (slot 1) DC and AC tables when
those slots are undefined. Quantisation tables, Huffman slots 2 and 3,
and Huffman tables used by progressive scans require explicit definitions.

### `uploadLimits`

```nim fragment
uploadLimits: JpegOptions = (output: joRgb, scale: jscFull, colour: jcDefault,
                             maxWidth: 65535, maxHeight: 65535,
                             maxSamples: 80000000, maxSourceBlocks: 1300000,
                             fill: 0'u8, fillAlpha: 0'u8, inverted: jiAuto,
                             fancy: true, maxScans: 50, stride: 0,
                             bottomUp: false, fillGuesses: false)
```

Limits for programs that take files from strangers. To change another field, copy
them: `var opts = uploadLimits`, then `opts.scale = jscEighth`.

At full size they admit grey and three-component pictures of up to 26,666,666 pixels
read as RGB, and 20,000,000 pixels from a CMYK or YCCK file or with four output
channels. A reduced scale admits larger pictures, while their source blocks fit: a
program with a limit in megapixels compares `peekJpeg`'s width times height with it.

They do not limit the bytes of a file: `readJpeg` takes that as `maxBytes`, 256 MiB by
default, so pass a smaller one too.

A progressive file of a few hundred bytes can still make `readJpeg` or `decodeJpeg`
take about 330 MiB, the returned pixels included.

### `describe`

```nim fragment
func describe(s: JpegStatus): string
```

A short phrase for a status, for a caller's message.

Raises nothing.

### `describe`

```nim fragment
func describe(picture: JpegPicture): string
```

Describes the status and names a recognized format when it is refused as non-JPEG.

Raises nothing.

### `describe`

```nim fragment
func describe(r: JpegResult): string
```

Describes the status and names a recognized format when it is refused as non-JPEG.

Raises nothing.

### `ok`

```nim fragment
func ok(r: JpegResult): bool
```

True for `jsOk`, including a successful header peek or an incomplete progressive script.

Raises nothing.

### `ok`

```nim fragment
func ok(status: JpegStatus): bool
```

True for `jsOk`.

Raises nothing.

### `ok`

```nim fragment
func ok(picture: JpegPicture): bool
```

True for `jsOk`. A picture that is not ok may still have pixels, for
example from a cut or damaged file.

Raises nothing.

### `outputChannels`

```nim fragment
func outputChannels(info: JpegInfo; output: JpegOutput): int
```

Samples per pixel of `output` for this stream, 0 when the combination is
impossible: `joCmyk` needs four components, and two components give only
`joStored` and `joGrey`.

Raises nothing.

## nimJPEGio/within

### `JpegWritten`

```nim fragment
JpegWritten = object
  status*: JpegStatus        ## `jsOk` on success, `jsTooLarge` for the byte limit, or the encoder's refusal.
  quality*: int              ## quality written, or 0 on refusal
  bytes*: int                ## bytes appended or written, or 0 on refusal
```

Outcome of a byte-limited JPEG write.

### `ok`

```nim fragment
func ok(written: JpegWritten): bool
```

Whether the JPEG was written.

Raises nothing.

### `encodeJpegWithin`

```nim fragment
proc encodeJpegWithin(pixels: openArray[byte]; width, height: int;
                      dst: var seq[byte]; maxBytes, minQuality: int;
                      opts = JpegEncodeOptions()): JpegWritten
```

Appends a JPEG at a quality that fits `maxBytes`, including segments.
Starts at `opts.quality` or tries only `minQuality` if the floor is higher.
Both qualities are clamped to 1..100, with 0 refused as `jsBadQuality`.
If the starting quality fits, its bytes match `encodeJpeg` at that quality.
Returns `jsTooLarge` if the search reaches the floor and its JPEG exceeds
the limit, or if the segments alone reach the limit. A limit of 0 or below
returns `jsTooLarge`.
JPEG sizes can dip as quality rises, so the search can miss higher fits.
Uses the pixel and option rules of `encodeJpeg`. On refusal `dst` is unchanged.
With `sharedTables`, use the returned quality in `writeJpegTables`.

Raises nothing.

### `encodeJpegWithin`

```nim fragment
proc encodeJpegWithin(picture: JpegPicture; dst: var seq[byte];
                      maxBytes, minQuality: int; opts = JpegEncodeOptions()): JpegWritten
```

Appends a byte-limited JPEG using the picture's size, layout and ink convention.
The search and refusal rules match the pixel overload.
ICC profile handling follows `encodeJpeg` for a picture. Any profile written
to the JPEG counts toward the limit.
With `sharedTables`, use the returned quality in `writeJpegTables`.

Raises nothing.

## nimJPEGio/writefile

### `writeJpeg`

```nim fragment
proc writeJpeg(path: string; pixels: openArray[byte]; width, height: int;
               opts = JpegEncodeOptions()): JpegStatus
```

Encodes pixels in memory, then writes a JPEG file at `path`.
Returns `jsOk` on success. An encoding refusal returns the encoder's status
and leaves the path untouched. `pixels` follows the length rule of
`encodeJpeg`, and `opts.stride` and `opts.bottomUp` say how its rows are stored.
Set `opts.alpha` to composite RGBA or BGRA over `opts.background`.
For an ordinary path, the JPEG is written to a new file in the target's
folder, which must be writable. The completed file replaces the target with
a rename. A symbolic link stays in place and its target is replaced. The
replacement keeps the permission bits and gets its own owner and access lists.
A file that the program may not write to raises `IOError`. Devices, pipes and
paths that name open descriptors such as `/dev/stdout` are written directly,
including through symbolic links.
Raises `IOError` naming the path if the file cannot be written or
replaced. A failed replacement leaves the old bytes in place or the path
absent. A failed direct write can leave part of the JPEG in the open file.
A program killed during replacement can leave a file named `.jpeg-*.tmp` in
the folder. Writing can block on the disk. On POSIX, a named pipe that
nobody reads makes the call wait in `open` until a reader comes.
The defaults are quality 75 and 4:2:0 chroma sampling. Pixels keep their
supplied orientation. Apply `upright` to a picture from `readJpeg` first
to keep its displayed orientation. With `sharedTables`, the file requires
the separate tables from `writeJpegTables` to decode.

Raises: IOError.

### `writeJpeg`

```nim fragment
proc writeJpeg(path: string; picture: JpegPicture; opts = JpegEncodeOptions()): JpegStatus
```

Writes a picture from `readJpeg` or `decodeJpeg` to a JPEG file.
Its size and pixel layout come from the picture, under the rules of
`encodeJpeg` for a `JpegPicture`: `opts.layout`, `opts.stride`
and `opts.bottomUp` are not looked at. Check `picture.ok` first, as a
partial picture is written too.
Use `alpha: jaStraight` to composite decoded RGBA or BGRA over the background.
For `joCmyk`, `picture.inverted` sets the input ink convention and
`opts.inverted` controls how the new JPEG stores the inks.
Pass `upright(picture)` to apply its orientation. The ICC profile follows
the same rules as `encodeJpeg`. Set `picture.profile = @[]` to omit it.
Use `copySegments` to explicitly copy metadata such as EXIF or XMP.
A refusal returns the encoder's status and leaves the path untouched.
Replacement, direct writes and `IOError` follow the same rules as the call
for a buffer of pixels.

Raises: IOError.

### `writeJpegWithin`

```nim fragment
proc writeJpegWithin(path: string; pixels: openArray[byte]; width, height: int;
                     maxBytes, minQuality: int; opts = JpegEncodeOptions()): JpegWritten
```

Writes a JPEG of pixels at a quality that fits `maxBytes`.
Searches in memory with the rules of `encodeJpegWithin` before opening the path.
File replacement, direct writes and `IOError` follow the rules of `writeJpeg`.
With `sharedTables`, use the returned quality in `writeJpegTables`.

Raises: IOError.

### `writeJpegWithin`

```nim fragment
proc writeJpegWithin(path: string; picture: JpegPicture;
                     maxBytes, minQuality: int; opts = JpegEncodeOptions()): JpegWritten
```

Writes a JPEG of a picture at a quality that fits `maxBytes`.
Searches in memory with the picture overload of `encodeJpegWithin` before opening
the path. File replacement, direct writes and `IOError` follow the rules of `writeJpeg`.
With `sharedTables`, use the returned quality in `writeJpegTables`.

Raises: IOError.
