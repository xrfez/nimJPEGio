## `types` defines the API data types, encoder options and shared decoder state. It has no decoder imports.

{.push raises: [].}

const
  MaxProgressiveScans* = 500
    ## The default limit on progressive scans. A scan beyond it returns `jsBadScan`.
    ## The writer uses 6 scans for grey, 10 for YCbCr, 14 for RGB and 18 for
    ## CMYK and YCCK.

  DefaultMaxSourceBlocks* = 1 shl 22
    ## The default limit on padded source blocks at a reduced scale.

  FastBits* = 9
    ## Mask an index into `Huff.fast` to this many bits, and hold at least that many.

type Huff* = object ## Index `vals` only below `nvals`, and only when `valid`.
  valid*: bool
  fast*: array[1 shl FastBits, uint16] ## length shl 8 or symbol; 0: longer than FastBits
  fastAc*: array[1 shl FastBits, int32]
    ## for an AC table: the code and its value bits together when they fit in FastBits,
    ## as `value shl 8 or run shl 4 or bits taken` (the value already extended, never 0);
    ## 0: the general path
  maxcode*: array[17, int32] ## last code of each length, -1 when none
  mincode*: array[17, int32]
  valptr*: array[17, int32]
  vals*: array[256, uint8]
  nvals*: int

type
  JpegStatus* = enum ## Outcome of a JPEG or metadata operation.
    jsOk ## the operation succeeded
    jsDamaged ## the scan data is invalid after `JpegResult.mcus` good MCUs
    jsTruncated ## the stream ends too soon, for example inside a scan or segment
    jsNotJpeg ## the data does not start with an SOI marker
    jsBadMarker ## a marker, a segment length or an order of segments is invalid
    jsBadFrame ## the frame header is invalid (a zero width, duplicate ids, ...)
    jsBadTable ## a DQT or DHT segment is invalid (over-subscribed codes, a bad length)
    jsMissingTable ## a scan names a quantisation or Huffman table that was never defined
    jsBadScan
      ## a scan header names a missing or repeated component or too many blocks, or
      ## (progressive) breaks the scan script rules or is beyond the scan limit
    jsNoScan ## the stream ends before any scan
    jsNoFrame ## the stream ends, or a scan starts, before a frame header
    jsArithmetic ## an arithmetic-coded frame or a DAC marker
    jsLossless ## lossless coding: not supported
    jsHierarchical ## a differential frame or a DHP or EXP marker
    jsPrecision ## a sample precision other than 8 bits
    jsDnl ## a zero frame height or a DNL marker, even with a nonzero frame height
    jsComponents ## a component count other than 1, 3 or 4
    jsBadSampling ## a sampling factor outside 1..4
    jsTooLarge
      ## the frame exceeds a dimension, sample, block or workspace limit, or
      ## metadata or the file exceeds its byte limit
    jsBufferSize ## a caller's buffer is too small, or packed pixels are too long
    jsBadColour ## the stated colour model or output does not fit the components
    jsBadSize ## invalid picture dimensions, stride, channel count or orientation
    jsAbsent ## the stream does not hold what was asked for
    jsBadMetadata ## the pieces of the metadata are missing, repeated or not valid

  JpegSegmentKind* = enum
    ## Kind of marker segment, identified by its marker and payload prefix.
    jkOther ## Any marker outside the kinds below, including scan headers.
    jkJfif ## An APP0 JFIF header.
    jkExif ## An APP1 EXIF segment.
    jkXmp ## An APP1 segment with standard XMP.
    jkXmpExtended ## An APP1 chunk of extended XMP.
    jkIcc ## An APP2 chunk of an ICC profile.
    jkAdobe ## An APP14 Adobe segment.
    jkComment ## A COM segment.

  JpegSegment* = object ## Where a marker segment lies in the caller's data.
    marker*: int ## Marker code, such as 0xE1 for APP1 or 0xDA for a scan header.
    kind*: JpegSegmentKind ## Kind determined from the marker and payload identifier.
    whole*: Slice[int] ## From the marker's 0xFF through the last byte of the segment.
    body*: Slice[int]
      ## Payload after the identifier, starting at the chunk number for ICC.

  JpegColour* = enum ## Colour model of the stored components.
    jcDefault ## (an option only) use the default rule; never reported in `JpegInfo`
    jcGrey ## one component
    jcYCbCr ## three components, luma and two chroma
    jcRgb ## three components, red green blue
    jcCmyk ## four components, cyan magenta yellow black
    jcYcck ## four components, YCbCr of the CMY part and black

  JpegInverted* = enum ## Storage convention for the four components of CMYK or YCCK.
    jiAuto ## Decode or encode inverted CMYK when an Adobe marker is present.
    jiYes ## the four components are stored as 255 minus the ink
    jiNo ## the four components are ink amounts

  JpegLayout* = enum ## Interleaved 8-bit samples, row after row.
    jlGrey ## one grey sample
    jlRgb ## red, green, blue
    jlRgba ## red, green, blue, alpha (alpha is discarded)
    jlCmyk ## cyan, magenta, yellow, black ink amounts (0: no ink)

  JpegSubsampling* = enum ## Chroma sampling of a written picture.
    jss420 ## half width and half height
    jss422 ## half width and full height
    jss444 ## full width and height

  JpegHuffman* = enum ## Choice of Huffman tables for baseline encoding.
    jhOptimised ## tables built from the picture's symbol counts
    jhStandard ## the standard tables from T.81 Annex K

  JpegDensityUnit* = enum ## Unit used for both density axes.
    juNone ## The density ratio gives only the shape of a pixel.
    juInch ## Pixels per inch.
    juCm ## Pixels per centimetre.
    juUnknown ## A unit number the metadata format does not define.

  JpegDensity* = object ## Pixels per unit along the stored image axes.
    x*, y*: float64 ## Zero if the value is unavailable.
    unit*: JpegDensityUnit ## Unit shared by both axes.

  JpegEncodeOptions* {.requiresInit.} = object
    ## Encode settings. Start with `JpegEncodeOptions()` for RGB input at quality 75.
    layout*: JpegLayout = jlRgb ## the input sample layout
    stride*: int = 0
      ## bytes from one row to the next. 0: tightly packed, and the pixels must be
      ## exactly the picture. Otherwise a longer buffer is allowed
    quality*: int = 75 ## libjpeg quality, clamped to 1..100
    colour*: JpegColour = jcDefault
      ## stored model; `jcDefault`: grey for `jlGrey`, YCbCr for RGB(A), CMYK for `jlCmyk`.
      ## `jcRgb` keeps RGB samples. Explicit `jcYcck` writes CMYK with subsampled
      ## colour for smaller files that print programs can read. For YCCK with
      ## `sharedTables`, set the reader's `JpegOptions.colour` to `jcYcck`.
      ## An incompatible model returns `jsBadColour`.
    subsampling*: JpegSubsampling = jss420
      ## Sampling of Cb and Cr in YCbCr or YCCK. Y and K stay full size.
      ## Grey, stored RGB and plain CMYK ignore this option.
    huffman*: JpegHuffman = jhOptimised
      ## Huffman table choice for baseline images and tables streams. Ignored
      ## when encoding a progressive image, which builds its own tables per scan.
    progressive*: bool = false
      ## Write libjpeg's default progressive scans. Huffman tables come from
      ## the picture for each coded scan, regardless of `huffman`.
      ## Annex K tables lack the symbols for end-of-band runs.
    restartInterval*: int = 0
      ## MCUs between restart markers, clamped to 0..65535 (0: none)
    sharedTables*: bool = false
      ## Omit APP markers, quantisation tables and any standard Huffman tables.
      ## Picture-specific Huffman tables stay in the image.
    inverted*: JpegInverted = jiAuto
      ## CMYK and YCCK storage. `jiYes` uses 255 minus ink, `jiNo` uses ink
      ## amounts, and `jiAuto` inverts only when writing the Adobe marker.
      ## With `jiNo` in a complete stream or `jiYes` with `sharedTables`, pass the
      ## same value in the reader's `JpegOptions.inverted` for grey or RGB conversion.
      ## The markers cannot signal those choices. Grey and RGB(A) input ignore it.
    density*: JpegDensity = JpegDensity(x: 1, y: 1, unit: juNone)
      ## JFIF density, rounded to whole numbers. Both sides must be finite and
      ## round to 1..65535, and the unit must be known. Stored RGB, CMYK, YCCK
      ## and `sharedTables` require the default (unitless 1 by 1).
      ## Store the density of RGB, CMYK and YCCK pictures in EXIF (`addExif`).
    segments*: seq[byte] = @[]
      ## Complete APPn and COM segments in file order. Build directly in
      ## `opts.segments` with `addSegment`, `addExif`, `addXmp`, `addIccProfile`
      ## or `addComment`, or copy them with `copySegments`. Malformed segments,
      ## JFIF and Adobe are refused.
      ## `sharedTables` requires an empty sequence.

  JpegOutput* = enum ## Layout of the interleaved samples produced by decoding.
    joStored ## the components as stored: 1, 3 or 4 samples per pixel
    joGrey ## one sample per pixel
    joRgb ## three samples per pixel
    joRgba ## four samples per pixel, the last 255 (`fillAlpha` in filled MCUs)
    joCmyk
      ## Four CMYK samples per pixel. Converts YCCK to CMYK and preserves the
      ## stored inversion convention. Use `joStored` for the stored components.

  JpegScale* = enum ## Reduction of each output axis, rounded up.
    jscFull ## Full size.
    jscHalf ## One half.
    jscQuarter ## One quarter.
    jscEighth ## One eighth.

  JpegOptions* {.requiresInit.} = object
    ## Decode settings and limits. Start with `JpegOptions()`, including when assigning `result`.
    output*: JpegOutput = joStored ## the layout of the output samples
    scale*: JpegScale = jscFull
      ## Output scale. Source axes still count against `maxWidth` and `maxHeight`.
      ## At reduced scales, `maxSamples` counts scaled samples. Entropy work
      ## follows the source block and scan counts. Lower `maxSourceBlocks` and
      ## `maxScans` for untrusted input. Use `peekJpeg` with the same options to
      ## check the reduced limits.
    colour*: JpegColour = jcDefault ## the colour model, or `jcDefault` for the rule
    maxWidth*: int = 65535 ## frames wider than this are refused (`jsTooLarge`)
    maxHeight*: int = 65535 ## frames higher than this are refused
    maxSamples*: int = 1 shl 26
      ## Caps both output area times source components and output area times
      ## output channels. At reduced scales, the area is scaled and entropy work
      ## follows source block and scan counts. Lower `maxSourceBlocks` and
      ## `maxScans` for untrusted input. Use `peekJpeg` with the same options to
      ## check the reduced limits.
    maxSourceBlocks*: int = DefaultMaxSourceBlocks
      ## Caps padded source blocks at reduced scales only. A scan may visit
      ## that many blocks regardless of `maxSamples`. For untrusted input,
      ## lower this and `maxScans` to limit entropy work, and use `peekJpeg`
      ## with the same options to check the reduced limits.
    fill*: byte = 0
      ## the value of every colour sample of an MCU that could not be decoded
    fillAlpha*: byte = 0 ## the alpha of such an MCU in `joRgba` (0: transparent)
    inverted*: JpegInverted = jiAuto
      ## whether four-component samples are stored inverted
    fancy*: bool = true
      ## triangle upsampling where it applies; false: replication. At `jscEighth`
      ## subsampled chroma is replicated either way, as libjpeg does.
    maxScans*: int = MaxProgressiveScans
      ## most scans of a progressive stream (`jsBadScan` beyond)

  JpegExifState* = enum ## State of the first EXIF header before the first scan.
    jeNone ## No EXIF segment before the first scan.
    jeRead
      ## IFD0 read successfully. Unstated numeric values are zero. The unit
      ## defaults to inch when the directory count is readable and there is no
      ## complete unit entry. If the count itself is cut short, the unit is `juNone`.
    jeDamaged ## Broken directory or value. Readable facts are still reported.

  JpegInfo* = object
    ## What the headers say about the picture. Damage within metadata payloads
    ## leaves decode status and pixels unchanged when segment lengths are valid
    ## and the JFIF and Adobe markers that guide colour interpretation are intact.
    width*, height*: int ## the source picture's size in pixels
    components*: int ## 1, 3 or 4
    precision*: int ## bits per sample (8)
    hSamp*, vSamp*: array[4, int]
      ## sampling factors per component (first `components` used)
    ids*: array[4, int] ## component identifiers as in the frame header
    progressive*: bool ## the frame is progressive (SOF2)
    incomplete*: bool
      ## progressive, set by a decode: the script ended before every
      ## coefficient reached its last bit (a coarser picture)
    jfif*: bool ## a JFIF segment was seen before the first scan
    adobe*: bool ## an Adobe APP14 segment was seen before the first scan
    adobeTransform*: int ## its transform byte (0 when `adobe` is false)
    inverted*: bool
      ## the marker convention assumes inverted samples (four components with Adobe)
    colour*: JpegColour ## the colour model by the default rule
    restartInterval*: int
      ## MCUs between restart markers in force at the first scan (0: none); a later
      ## change governs the scans after it and is not reported

    density*: JpegDensity ## Density from the last JFIF header before the first scan.
    exif*: JpegExifState ## State of the first EXIF header before the first scan.
    exifDensity*: JpegDensity
      ## Density from that EXIF header. If the directory count is readable and
      ## there is no complete unit entry, the unit defaults to inch. If the
      ## count itself is cut short, the unit is `juNone`.
    orientation*: int
      ## EXIF orientation (1..8), or zero if unavailable or invalid.
      ## Decoding leaves pixels in stored order. Use `orientPixels` or `upright`
      ## to apply this value. 1 is upright, 2..8 are the EXIF turns and mirrors,
      ## and 5..8 swap width and height (and the density axes).
    icc*: bool ## An ICC segment was seen before the first scan.
    xmp*: bool ## A standard or extended XMP segment was seen before the first scan.

  JpegResult* = object ## The outcome of a peek or a decode.
    status*: JpegStatus ## what stopped it, or no problem; `describe` words it
    info*: JpegInfo ## valid once the frame header has been read
    written*: int
      ## bytes of the buffer holding a picture (0: the buffer was not touched)
    mcus*: int ## MCUs decoded without a fault
    mcusTotal*: int ## MCUs in the picture

  JpegPicture* = object ## Decoded pixels and their source metadata.
    status*: JpegStatus ## outcome, including input limits and partial decoding
    info*: JpegInfo ## source metadata, including after `upright`
    width*, height*, channels*: int ## dimensions and channels of `pixels`
    orientation*: int ## turn still to apply (1: upright, 0: unavailable)
    pixels*: seq[byte] ## interleaved samples in packed rows, empty without a picture

  JpegTables* = object
    ## Quantisation and Huffman tables, read from a tables-only stream or
    ## carried over from earlier. A default value holds no table.
    quant: array[4, array[64, uint16]] # in zigzag order
    hasQuant: array[4, bool]
    dc: array[4, Huff]
    ac: array[4, Huff]

func describe*(s: JpegStatus): string =
  ## A short phrase for a status, for a caller's message.
  case s
  of jsOk: "no problem"
  of jsDamaged: "the image data is damaged"
  of jsTruncated: "the image data ends too soon"
  of jsNotJpeg: "not a JPEG stream"
  of jsBadMarker: "a marker or segment is not valid"
  of jsBadFrame: "the frame header is not valid"
  of jsBadTable: "a quantisation or Huffman table is not valid"
  of jsMissingTable: "a table used by the image was never defined"
  of jsBadScan: "a scan header is not valid"
  of jsNoScan: "the stream has no image data"
  of jsNoFrame: "the stream has no frame header"
  of jsArithmetic: "arithmetic coding is not supported"
  of jsLossless: "lossless JPEG is not supported"
  of jsHierarchical: "hierarchical JPEG is not supported"
  of jsPrecision: "only 8-bit samples are supported"
  of jsDnl: "a frame height defined by a DNL marker is not supported"
  of jsComponents: "only 1, 3 or 4 components are supported"
  of jsBadSampling: "a sampling factor is not in 1..4"
  of jsTooLarge: "the picture, metadata or file exceeds the configured limit"
  of jsBufferSize: "the buffer size does not fit the picture"
  of jsBadColour: "the colour model or output does not fit the components"
  of jsBadSize: "invalid dimensions, stride, channels or orientation"
  of jsAbsent: "the stream does not hold what was asked for"
  of jsBadMetadata: "the pieces of the metadata are missing, repeated or not valid"

func ok*(r: JpegResult): bool {.inline.} =
  ## True for `jsOk`, including a successful header peek or an incomplete progressive script.
  r.status == jsOk

type
  Comp* = object
    ## One frame component. Its plane is `stride` by `rows`, padded to whole MCUs.
    id*, h*, v*, tq*: int
    bw*, bh*: int ## source blocks in a non-interleaved scan
    gridW*, gridH*: int ## source blocks padded to whole MCUs
    side*: int ## samples along one side of a transformed block
    cw*, ch*: int ## visible samples
    stride*, rows*: int ## padded samples, gridW * side by gridH * side
    scanned*: bool

  JpegDecoder* = object
    ## Reusable workspace for decoding pictures one after the other. It grows
    ## when a decode needs more capacity, for example for a larger picture or a
    ## progressive picture after decoding only baseline pictures. Use one per thread.
    tabs: JpegTables
    info: JpegInfo
    opts: JpegOptions = JpegOptions()
    pos: int
    sosA, sosB: int
    hasFrame, eoi, sawEoi, started: bool
    ri: int
    ncomp, mcusX, mcusY: int
    outW, outH: int ## picture size in output pixels
    mcuW, mcuH: int ## one whole MCU in output pixels
    comps: array[4, Comp]
    planes: array[4, seq[byte]]
    done: array[4, seq[bool]]
    model: JpegColour
    peeking: bool
    inverted: bool
    rows: array[4, seq[byte]]
    xmaps: array[4, seq[int32]]
    valid, rowValid: seq[bool]
    coefs: array[4, seq[int16]] ## progressive: quantised coefficients, zigzag order
    coefAl: array[4, array[64, int8]]
      ## progressive: point transform reached, -1 none yet
    pquant: array[4, array[64, uint16]] ## progressive: quantisation tables as first used
    pquantSet: array[4, bool]
    scans: int ## progressive: scans accepted so far

func outputChannels*(info: JpegInfo, output: JpegOutput): int =
  ## Samples per pixel of `output` for this stream, 0 when the combination is
  ## impossible (`joCmyk` needs four components).
  case output
  of joStored:
    info.components
  of joGrey:
    1
  of joRgb:
    3
  of joRgba:
    4
  of joCmyk:
    if info.components == 4: 4 else: 0
