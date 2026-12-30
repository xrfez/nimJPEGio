## Reads sequential and progressive JPEG and writes both with 8-bit
## samples. Use `readJpeg` to read a file or `decodeJpeg` to decode bytes in
## memory; both give a `JpegPicture`, checked with `ok`. Use `peekJpegFile` for
## a file's dimensions and metadata without decoding. To decode into your own
## buffer, size it with `peekJpeg` and `outputSize`, and set `stride` and `bottomUp`
## for the rows of a surface or a bitmap. Use `startRows` and `nextRows` to read a
## picture larger than memory a few rows at a time. Use `writeJpeg` to write
## a file, or `encodeJpeg` to append a JPEG to a buffer.
##
## Writing
## =======
## `encodeJpeg` appends a JPEG from interleaved grey, RGB, RGBA, BGR, BGRA or
## CMYK pixels. The alpha of RGBA and BGRA is discarded unless `alpha` is set,
## which composites the pixels over `background`.
## Set `stride` for padded rows and `bottomUp` when the bottom row comes first.
## `encodeJpeg` and `writeJpeg` also take a `JpegPicture`, whose
## size and layout they use. Grey and YCbCr streams carry JFIF. RGB, RGBA, BGR and BGRA
## default to YCbCr. The defaults are baseline, quality 75, 4:2:0 sampling and optimised
## Huffman tables. Set `progressive: true` for libjpeg's default progressive
## scan script, which builds Huffman tables from the picture for each coded scan.
## Use `colour: jcRgb` for stored RGB. Stored RGB and CMYK use full-size
## components and carry Adobe transform 0 in complete streams. With CMYK
## input, CMYK is the default. Choose `colour: jcYcck` to write CMYK with
## subsampled colour for smaller files that print programs can read.
## Y and K stay full size, and complete YCCK streams carry Adobe transform 2.
## Supply CMYK buffers as ink amounts (zero for no ink). When you pass a
## `JpegPicture`, its `inverted` field says how to interpret the inks.
## The default `jiAuto` uses 255 minus ink when writing Adobe and ink amounts
## in abbreviated streams.
## For `jiNo` in a complete stream or `jiYes` with `sharedTables`, pass the
## same value in the reader's `JpegOptions.inverted` to interpret the inks.
## The markers cannot signal those choices. With `sharedTables`, YCCK has no
## Adobe marker to identify the model, so pass `JpegOptions.colour: jcYcck` too.
## Reuse a `JpegEncoder` across pictures.
## For abbreviated streams, set `sharedTables` and use `writeJpegTables` once
## with the same options. The tables depend only on quality, whether the
## model uses chroma tables (YCbCr or YCCK), and the Huffman choice.
## A different quality gives wrong colours that no status reports.
## Such streams omit APP markers and quantisation tables. Baseline can share
## standard Huffman tables. Progressive carries its own Huffman tables.
## When a container already holds the tables, read them with `readJpegTables`
## and pass them to the `encodeJpeg` overload with `JpegTables`.
## Set `opts.density` for grey and YCbCr JFIF density and build metadata directly
## in `opts.segments` with `addSegment`, `addExif`, `addXmp`, `addIccProfile` or
## `addComment`. The encoder writes those segments in order after JFIF or Adobe.
## Picture writes carry `picture.profile`. ICC segments in `opts.segments`
## take precedence.
## `copySegments` appends the metadata segments of another JPEG to
## `opts.segments`, and `setOrientation` sets the EXIF orientation there: 1 for
## pixels that were turned upright.
## With `sharedTables`, use the default density and leave `opts.segments` empty.
## Use `encodeJpegWithin` or `writeJpegWithin` to set a byte limit and a quality
## floor. The result reports the quality used and the number of bytes written.
##
## What is decoded
## ===============
## * Sequential Huffman coding, 8-bit samples: baseline (SOF0) and extended
##   sequential (SOF1, which may use four tables of each kind and 16-bit
##   quantisation tables). Frames of webcams and AVI files that leave out the
##   standard Huffman tables decode too.
## * Progressive Huffman coding (SOF2), 8-bit: scan scripts allowed by the
##   standard (T.81 Annex G) within `JpegOptions.maxScans`. This includes DC and AC
##   scans, spectral selection, successive approximation (first and refinement
##   scans, with end-of-band runs and correction bits), interleaved DC scans and
##   restart intervals. The coefficients of the whole picture are kept until the
##   last scan, then transformed once.
## * 1 to 4 components with sampling factors 1..4 in each direction (4:4:4,
##   4:2:2, 4:2:0, 4:1:1 and unusual ones; ratios that are not whole numbers
##   are decoded by replication but were not compared with another decoder);
##   interleaved and non-interleaved scans.
## * DQT (8- and 16-bit entries), DHT, DRI and restart markers, fill bytes,
##   byte stuffing. JFIF and Adobe segments contribute to the colour model.
##   JFIF and EXIF density, EXIF orientation, and ICC and XMP presence are
##   reported in `JpegInfo` from the headers before the first scan.
## * Tables from a separate stream (`readJpegTables`): a TIFF's JPEGTables tag
##   or a PDF's shared tables are read once and the many image streams that go
##   with them decode against them; tables inside an image stream override.
##
## What is refused, each with its own status
## =========================================
## Arithmetic coding or a DAC marker, lossless coding, differential frames or
## DHP or EXP markers, precision other than 8 bits, a zero frame height or a
## DNL marker, and any component count other than 1 to 4.
## Decoding stops once the picture is complete, so later markers are skipped.
##
## Progressive scan scripts
## ========================
## A scan header that the standard forbids is refused with `jsBadScan`, and what the
## scans before it gave is the picture: a DC scan (Ss 0) has Se 0 and may have several
## components, an AC scan has exactly one; Ss <= Se <= 63; Ah and Al are at most 13 and
## a refinement has Al = Ah - 1. Each coefficient of each component is sent once (Ah 0,
## which must not have been sent before) and then refined one bit at a time, each scan
## of a bit following the one of the bit above it; a scan that repeats, overlaps,
## skips a bit or refines what was never sent is refused (a corrupt file may therefore
## show less than a decoder that only warns would show). Together with a limit of
## `JpegOptions.maxScans` scans (default `MaxProgressiveScans`, 100; a caller may lower
## or raise it), this bounds the time: the worst work is `maxScans` passes over the source block
## grid, whatever
## the stream says (a scan sent 500 times is refused at its second sending). The first scan of a component needs its quantisation table (it is the table
## as first used that dequantises the whole component), and a scan needs the Huffman
## tables it uses at its own place in the stream (tables may be defined again between
## scans). A block whose DC has been decoded counts as good; the AC data refine it.
## A script need not send everything: when whole scans are followed by the end of image
## and the DC of every component was sent, the status is `jsOk`, and `JpegInfo.incomplete`
## says that the script ended before every coefficient reached its last bit (the picture
## is then coarser; libjpeg's block smoothing of such pictures is not done). When all scans
## of a complete script decode cleanly, the result is `jsOk` and the full picture even
## without the end-of-image marker. A stream cut inside a scan or between scans before
## the script is complete, or ending before the DC of a component, gives `jsTruncated`
## if there is no earlier fault. The picture keeps what the scans gave it, with `mcus`
## counting the MCUs with their DC. A block that the cut falls inside keeps what the
## scans before gave it.
##
## Decoding hostile input
## ======================
## No decode raises an exception, by rows or whole. `readJpeg` and `writeJpeg` raise `IOError` only
## for file errors. Decode allocations use checked sizes. The caller
## sets the largest width, height and sample count (`JpegOptions`); a frame
## above them is refused before any allocation (a 140-byte stream that claims
## 20000 x 20000 is refused by the default limits at its frame header). Every
## index and size is tested by an ordinary `if`, so a `-d:danger` build is as
## safe as a debug build, with these exceptions: the bit reader, the block
## decoders (sequential and progressive), the inverse DCT and the row kernels (upsampling, colour
## conversion, packing) run with the compiler's overflow and bounds checks off.
## They are safe because of invariants stated at each of them (the lengths of
## the rows are tested before the loop, the table indices are masked or tested,
## the arithmetic is on 64-bit values, or on 32-bit ones within the limits proved at
## `FastIdctLimit` and `ReducedIdctLimit`), and `-d:jpegChecked` turns
## the checks back on in debug and release builds.
## The indexing of the states of blocks and MCUs and of
## the planes by block coordinates (in the scan and in the output stage) is
## not tested by an `if` of its own: it is correct by construction from the
## frame geometry (the grids are sized from it) and is checked by the compiler
## in debug and release builds; only `-d:danger` leaves it unchecked.
##
## The pixels take `outputSize(info, opts)` bytes, the padding of a `stride` included. Read
## by rows they take no more than the buffer you pass to `nextRows`, one row at least. The
## limits count the whole picture then too.
## A sequential picture whose first scan holds every component is decoded with one or two
## rows of MCUs in memory. Every other picture, and one decoded over its own input, needs
## the component planes of the whole picture. At full size these may use up to twice
## `maxSamples` bytes plus 4 MiB. Reduced decodes size
## the component planes at the selected scale, with whole-MCU padding.
## Progressive decoding also needs 128 bytes per padded source block. At reduced
## scales that store is capped at four times `maxSamples` bytes plus 8 MiB.
## A reusable `JpegDecoder` retains its workspace until reset with `JpegDecoder()`
## or dropped. It keeps no reference to the input. Use a separate decoder per thread.
##
## A damaged or cut scan can still give a picture: `decodeJpeg` says what it holds.
## Such a `JpegPicture` is not `ok` but has pixels.
##
## Output
## ======
## A decode gives interleaved 8-bit samples, row after row, in the `pixels` of a
## `JpegPicture` or in a buffer the caller owns. They are RGB unless
## `JpegOptions.output` asks for grey, RGBA or BGRA (alpha 255), BGR, CMYK or the
## components as stored (`joStored`, chroma upsampled to full size, no colour conversion).
## In your own buffer the rows are tightly packed from the top, unless
## `JpegOptions.stride` sets the bytes from one row to the next or `bottomUp` puts the
## bottom row first. The bytes between the rows are never written. A `JpegPicture`
## always has packed rows from the top. See `JpegPicture.profile` for the source
## ICC profile.
## In a partly decoded picture the alpha of the filled MCUs is
## `JpegOptions.fillAlpha` (0, transparent, by default).
## For display, apply the EXIF orientation reported by `JpegInfo.orientation`.
## Use `orientPixels` for a buffer or `upright` for a `JpegPicture`.
## Orientations 5..8 swap width and height (and the density axes).
##
## Set `JpegOptions.colour` when the container states the colour model, as in TIFF
## or PDF. With `jcDefault`, the decoder uses the rule documented under `JpegColour`.
##
## Two components, as in PDF images of two inks, have no model: `JpegInfo.colour` is
## `jcDefault`. `joStored` gives both samples of a pixel and `joGrey` the first
## component. Every other output, the default too, and every model the caller states
## give `jsBadColour`, with `JpegInfo.components` 2 to tell the case.
##
## An Adobe marker signals inverted CMYK, where 255 means no ink.
## `JpegInfo.inverted` reports this convention from the markers. `joStored`
## returns the stored components and `joCmyk` converts YCCK to CMYK while
## preserving inversion. `JpegPicture.inverted` reports the ink convention of
## its `joCmyk` pixels. For inverted CMYK, compute `255 - v` to get an ink
## amount. By default the reader treats samples as inverted when Adobe is
## present and as ink amounts otherwise. Use `JpegOptions.inverted` to override
## the convention the reader uses. Conversion to grey or RGB uses
## `R = (1 - C)(1 - K)` (likewise G and B) and is approximate: it knows nothing
## of inks or profiles. YCCK is converted to CMYK as libjpeg does (the YCC part
## to RGB, then C, M, Y = 255 minus R, G, B, K unchanged).
##
## The inverse DCT is the integer "accurate" form with 13-bit constants (the
## factorisation uses 12 multiplications and the
## constants are the cosines of the factorisation times 2^13), exact to the
## standard's tolerance for 8-bit data. Chroma is upsampled with the triangle
## filter ("fancy") for 2:1 horizontally with 1:1 or 2:1 vertically (and 1:1
## horizontally with 2:1 vertically), and by replication for every other
## ratio; `JpegOptions.fancy = false` replicates everywhere, and so does
## `jscEighth`. YCbCr to RGB uses the JFIF equations in 16-bit fixed point.
##
## Header metadata
## ===============
## `peekJpeg` and `decodeJpeg` report metadata from before the first scan.
## The last JFIF segment with a complete header supplies `info.density`. The
## first EXIF segment supplies `info.exifDensity` and `info.orientation` from
## its first TIFF directory. See `JpegInfo` for how metadata damage affects
## decoding. Use `pixelsPerInch` to prefer complete JFIF density
## in a physical unit, falling back to EXIF density.
## Use `stripMetadata` before sharing a JPEG, or `replaceMetadata` to supply
## your own segments. Both copy the coded picture without decoding it.
## Both accept files or byte buffers. Without an end-of-image marker, unmarked
## bytes stay while the stream is still in a scan.

import
  ./nimJPEGio/[
    decoder, decoderstate, encodeoptions, encoder, files, markers, metacopy, metadata,
    orient, picture, rowreader, segmentbuild, segmentwalk, types, within, writefile,
  ]

export
  JpegStatus, JpegColour, JpegInverted, JpegOutput, JpegScale, JpegOptions, JpegInfo,
  JpegFormat, JpegResult, JpegTables, JpegDecoder, JpegPicture, MaxProgressiveScans,
  uploadLimits, describe, ok, outputChannels, outputWidth, outputHeight, outputSize,
  peekJpeg, peekJpegFile, decodeJpeg, readJpeg, readJpegTables, JpegRows, startRows,
  nextRows

export
  JpegSegmentKind, JpegSegment, jpegSegments, readIccProfile, JpegDensityUnit,
  JpegDensity, JpegExifState, pixelsPerInch, orientPixels, upright, addSegment, addExif,
  addXmp, addIccProfile, addComment, copySegments, setOrientation, replaceMetadata,
  stripMetadata

export
  JpegLayout, JpegAlpha, JpegSubsampling, JpegHuffman, JpegEncodeOptions, JpegEncoder,
  encodeJpeg, writeJpeg, writeJpegTables, JpegWritten, encodeJpegWithin, writeJpegWithin
