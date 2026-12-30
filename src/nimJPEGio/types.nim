## Defines JPEG API types, shared tables and status helpers.

{.push raises: [].}

const
  # An empty scan still costs work for every block of its component, so the default stays
  # low; libjpeg's own script has 10 scans for YCbCr pictures.
  MaxProgressiveScans* = 100
    ## The default limit on progressive scans. A scan beyond it returns `jsBadScan`.
    ## The writer uses 6 scans for grey, 10 for YCbCr, 14 for RGB and 18 for
    ## CMYK and YCCK.

  DefaultMaxSourceBlocks* = 1 shl 22
    ## The default limit on padded source blocks at a reduced scale.

  IccHeaderSize* = 128 ## Bytes in an ICC profile header.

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
    jsDamaged
      ## some of the scan data is invalid; `JpegResult.mcus` MCUs are good, and the
      ## others are guesses or filled
    jsTruncated ## the stream ends too soon, for example inside a scan or segment
    jsNotJpeg ## the data does not start with an SOI marker or is JPEG-LS
    jsBadMarker ## a marker, a segment length or an order of segments is invalid
    jsBadFrame ## the frame header is invalid (a zero width, duplicate ids, ...)
    jsBadTable
      ## a table is invalid or has 16-bit quantisation precision in a baseline encode
    jsMissingTable ## a required quantisation or Huffman table is undefined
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
    jsComponents ## a component count other than 1 to 4
    jsBadSampling ## a sampling factor outside 1..4
    jsTooLarge
      ## the frame exceeds a dimension, sample, block or workspace limit, or
      ## metadata or the file exceeds its byte limit
    jsBufferSize ## a caller's buffer is too small, or packed pixels are too long
    jsBadColour ## the stated colour model or output does not fit the components
    jsBadSize ## invalid picture dimensions, stride, channel count or orientation
    jsAbsent ## the stream does not hold what was asked for
    jsBadMetadata ## the pieces of the metadata are missing, repeated or not valid
    jsRowState
      ## `nextRows` was called without a picture from `startRows`, with `data` of another
      ## length, or with a buffer that shares memory with `data`
    jsBadQuality
      ## `JpegEncodeOptions.quality` is 0, as in options that were never set, so
      ## nothing is written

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

  JpegColour* = enum
    ## Colour model of the stored components.
    ##
    ## When reading with `jcDefault`, only markers before the first scan count.
    ## One component is grey and two have no inferred model. Four components are CMYK
    ## with no Adobe marker or with Adobe transform 0, and YCCK with any other Adobe
    ## transform; JFIF is ignored. Three components take the first rule that matches:
    ##
    ## - JFIF: YCbCr.
    ## - Adobe transform 0: RGB.
    ## - Any other Adobe transform: YCbCr.
    ## - Component IDs `R`, `G`, `B` in that order: RGB.
    ## - Otherwise: YCbCr.
    jcDefault
      ## As an option: use the default rule. In `JpegInfo`: no rule names a model, as with
      ## two components.
    jcGrey ## one component
    jcYCbCr ## three components, luma and two chroma
    jcRgb ## three components, red green blue
    jcCmyk ## four components, cyan magenta yellow black
    jcYcck ## four components, YCbCr of the CMY part and black

  JpegInverted* = enum ## Storage convention for the four components of CMYK or YCCK.
    jiAuto ## Decode or encode inverted CMYK when an Adobe marker is present.
    jiYes ## the four components are stored as 255 minus the ink
    jiNo ## the four components are ink amounts

  JpegDensityUnit* = enum ## Unit used for both density axes.
    juNone ## The density ratio gives only the shape of a pixel.
    juInch ## Pixels per inch.
    juCm ## Pixels per centimetre.
    juUnknown ## A unit number the metadata format does not define.

  JpegDensity* = object ## Pixels per unit along the stored image axes.
    x*, y*: float64 ## Zero if the value is unavailable.
    unit*: JpegDensityUnit ## Unit shared by both axes.

  JpegOutput* = enum ## Layout of the interleaved samples produced by decoding.
    joStored ## the components as stored: 1 to 4 samples per pixel
    joGrey ## one sample per pixel; of two components the first alone
    joRgb ## red, green, blue
    joRgba ## red, green, blue, alpha (255 or `fillAlpha` in filled MCUs)
    joCmyk
      ## Four CMYK samples per pixel. Converts YCCK to CMYK and preserves the
      ## stored inversion convention. Use `joStored` for the stored components.
    joBgr ## blue, green, red
    joBgra ## blue, green, red, alpha (255 or `fillAlpha` in filled MCUs)

  JpegScale* = enum ## Reduction of each output axis, rounded up.
    jscFull ## Full size.
    jscHalf ## One half.
    jscQuarter ## One quarter.
    jscEighth ## One eighth.

  JpegOptions* {.requiresInit.} = object
    ## Decode settings and limits. Start with `JpegOptions()`, including when assigning `result`.
    output*: JpegOutput = joRgb
      ## The layout of the output samples. `joStored` gives them as the file stores
      ## them, without colour conversion.
    scale*: JpegScale = jscFull
      ## Output scale. Source axes still count against `maxWidth` and `maxHeight`.
      ## At reduced scales, `maxSamples` counts scaled samples. Entropy work
      ## follows the source block and scan counts. Lower `maxSourceBlocks` and
      ## `maxScans` for untrusted input. Use `peekJpeg` with the same options to
      ## check the reduced limits.
    colour*: JpegColour = jcDefault
      ## The colour model for decoding, or `jcDefault` for the rule under `JpegColour`.
    maxWidth*: int = 65535 ## frames wider than this are refused (`jsTooLarge`)
    maxHeight*: int = 65535 ## frames higher than this are refused
    maxSamples*: int = 1 shl 28
      ## Caps both output area times source components and output area times
      ## output channels, never the padding of `stride`. The default admits 89
      ## megapixels in RGB. At reduced scales, the area is scaled and entropy work
      ## follows source block and scan counts. Lower `maxSourceBlocks` and `maxScans`
      ## for untrusted input. Use `peekJpeg` with the same options to check the
      ## reduced limits.
    maxSourceBlocks*: int = DefaultMaxSourceBlocks
      ## Caps padded source blocks at reduced scales only. A scan may visit
      ## that many blocks regardless of `maxSamples`. For untrusted input,
      ## lower this and `maxScans` to limit entropy work, and use `peekJpeg`
      ## with the same options to check the reduced limits.
    fill*: byte = 0
      ## the value of every colour sample of a missing MCU, one that was not decoded to
      ## its end; an MCU that a sequential scan decodes behind a bad code is a guess, which
      ## is shown unless `fillGuesses` is set
    fillAlpha*: byte = 0
      ## the alpha of a missing MCU in RGBA or BGRA (0: transparent); a guess that is
      ## shown has 255
    inverted*: JpegInverted = jiAuto
      ## whether four-component samples are stored inverted
    fancy*: bool = true
      ## triangle upsampling where it applies; false: replication. At `jscEighth`
      ## subsampled chroma is replicated either way, as libjpeg does.
    maxScans*: int = MaxProgressiveScans
      ## most scans of a progressive stream (`jsBadScan` beyond)
    stride*: int = 0
      ## Bytes from one row of the caller's buffer to the next. 0: tightly packed. Less
      ## than the bytes of a row is `jsBadSize`. The bytes between the rows are not
      ## written, and the last row needs none behind it. Calls that give a
      ## `JpegPicture` ignore this.
    bottomUp*: bool = false
      ## The first row of the caller's buffer is the bottom row of the picture. Calls
      ## that give a `JpegPicture` ignore this.
    fillGuesses*: bool = false
      ## Treats every MCU that would be a guess as missing: it holds `fill`, and
      ## `fillAlpha` in RGBA or BGRA, and smooth enlarging takes no samples from its
      ## guessed blocks. `status` and `mcus` are the same either way. A progressive
      ## picture has no guesses.

  JpegExifState* = enum ## State of the first EXIF header before the first scan.
    jeNone ## No EXIF segment before the first scan.
    jeRead
      ## IFD0 read successfully. Unstated numeric values are zero. The unit
      ## defaults to inch when the directory count is readable and there is no
      ## complete unit entry.
    jeDamaged
      ## Broken directory or value. Readable facts are still reported. If the
      ## directory count itself is cut short, the unit is `juNone`. The first
      ## complete unit entry decides the unit, even when wrong: ResolutionUnit
      ## as LONG leaves `juNone`.

  JpegFormat* = enum
    ## Format identified from the input. `$` gives its name for a message.
    jfUnknown = "unknown"
    jfJpeg = "JPEG"
    jfJpegLs = "JPEG-LS"
    jfJpeg2000 = "JPEG 2000"
    jfJpegXl = "JPEG XL"
    jfPng = "PNG"
    jfGif = "GIF"
    jfWebp = "WebP"
    jfHeic = "HEIC"
    jfAvif = "AVIF"
    jfTiff = "TIFF"
    jfHtml = "HTML or XML"
    jfEmpty = "empty"

  JpegInfo* = object
    ## What the headers say about the picture. Damage within metadata payloads
    ## leaves decode status and pixels unchanged when segment lengths are valid
    ## and the JFIF and Adobe markers that guide colour interpretation are intact.
    width*, height*: int ## the source picture's size in pixels
    components*: int
      ## 1 to 4. Nothing says what two mean, so only `joStored` and `joGrey` read them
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
    colour*: JpegColour
      ## The model inferred by the rule under `JpegColour`, even when an option
      ## overrides it. For two components this field is `jcDefault`.
    restartInterval*: int
      ## MCUs between restart markers in force at the first scan (0: none); a later
      ## change governs the scans after it and is not reported

    density*: JpegDensity ## Density from the last JFIF header before the first scan.
    exif*: JpegExifState ## State of the first EXIF header before the first scan.
    exifDensity*: JpegDensity
      ## Density from that EXIF header. If the directory count is readable and
      ## there is no complete unit entry, the unit defaults to inch. The first
      ## whole unit entry decides the unit, even when wrong: ResolutionUnit as
      ## LONG leaves `juNone`. `pixelsPerInch` passes over an EXIF density
      ## without a physical unit. If the count itself is cut short, the unit is
      ## `juNone`.
    orientation*: int
      ## EXIF orientation (1..8), or zero if unavailable or invalid.
      ## Decoding leaves pixels in stored order. Use `orientPixels` or `upright`
      ## to apply this value. 1 is upright, 2..8 are the EXIF turns and mirrors,
      ## and 5..8 swap width and height (and the density axes).
    icc*: bool ## An ICC segment was seen before the first scan.
    xmp*: bool ## A standard or extended XMP segment was seen before the first scan.
    format*: JpegFormat
      ## Set even without a frame. `jfUnknown` means no recognized format or no inspection.

  JpegResult* = object ## The outcome of a peek or a decode.
    status*: JpegStatus ## the first fault, or no problem; `describe` words it
    info*: JpegInfo ## includes the format even before a frame header is read
    written*: int
      ## bytes of the picture that this call put in the buffer (0: the buffer was not
      ## touched). The bytes that `JpegOptions.stride` leaves between the rows are not in it
    mcus*: int
      ## MCUs decoded without a fault, wherever they are in the picture. Those shown
      ## behind a bad code do not count, up to the next restart marker. After damage the
      ## good ones need not be the first, and the result does not say which they are.
    mcusTotal*: int ## MCUs in the picture

  JpegPicture* = object ## Decoded pixels and their source metadata.
    status*: JpegStatus ## outcome, including input limits and partial decoding
    info*: JpegInfo ## source metadata, including after `upright`
    width*, height*, channels*: int ## dimensions and channels of `pixels`
    orientation*: int
      ## turn still to apply (1: upright, 0: unavailable). A refused picture
      ## (no pixels, 0 x 0) can still carry 2..8 from the file, and `upright`
      ## leaves it as it is.
    output*: JpegOutput ## layout of `pixels`, as asked for in the options
    inverted*: bool
      ## True when `joCmyk` pixels are 255 minus ink, as determined by the
      ## decode options and source markers. False: they are ink amounts, 0 for no
      ## ink. Always false for the other outputs.
    pixels*: seq[byte] ## interleaved samples in packed rows, empty without a picture
    profile*: seq[byte]
      ## Source ICC profile, empty if the chunks are missing or damaged, contain
      ## fewer than 128 bytes, or the decode wrote no pixels.
      ## Set `picture.profile = @[]` to omit it when writing the picture.

  JpegTables* = object
    ## Quantisation and Huffman tables, read from a tables-only stream or
    ## carried over from earlier. A default value holds no table.
    ## Image definitions override caller tables. Sequential scans use the T.81
    ## Annex K luminance (slot 0) and chrominance (slot 1) DC and AC tables when
    ## those slots are undefined. Quantisation tables, Huffman slots 2 and 3,
    ## and Huffman tables used by progressive scans require explicit definitions.
    quant: array[4, array[64, uint16]] # in zigzag order
    hasQuant: array[4, bool]
    wideQuant: array[4, bool] # DQT precision, even when every step fits in a byte
    dc: array[4, Huff]
    ac: array[4, Huff]

const uploadLimits*: JpegOptions =
  JpegOptions(maxSamples: 80_000_000, maxSourceBlocks: 1_300_000, maxScans: 50)
  ## Limits for programs that take files from strangers. To change another field, copy
  ## them: `var opts = uploadLimits`, then `opts.scale = jscEighth`.
  ##
  ## At full size they admit grey and three-component pictures of up to 26,666,666 pixels
  ## read as RGB, and 20,000,000 pixels from a CMYK or YCCK file or with four output
  ## channels. A reduced scale admits larger pictures, while their source blocks fit: a
  ## program with a limit in megapixels compares `peekJpeg`'s width times height with it.
  ##
  ## They do not limit the bytes of a file: `readJpeg` takes that as `maxBytes`, 256 MiB by
  ## default, so pass a smaller one too.
  ##
  ## A progressive file of a few hundred bytes can still make `readJpeg` or `decodeJpeg`
  ## take about 330 MiB, the returned pixels included.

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
  of jsComponents: "only 1 to 4 components are supported"
  of jsBadSampling: "a sampling factor is not in 1..4"
  of jsTooLarge: "the picture, metadata or file exceeds the configured limit"
  of jsBufferSize: "the buffer size does not fit the picture"
  of jsBadColour: "the colour model or output does not fit the components"
  of jsBadSize: "invalid dimensions, stride, channels or orientation"
  of jsAbsent: "the stream does not hold what was asked for"
  of jsBadMetadata: "the pieces of the metadata are missing, repeated or not valid"
  of jsRowState: "the call for rows does not fit the picture that was started"
  of jsBadQuality: "quality 0 is refused: options that were never set have it"

func describe(status: JpegStatus, format: JpegFormat): string =
  result = describe(status)
  if status == jsNotJpeg:
    case format
    of jfUnknown, jfJpeg:
      discard
    of jfEmpty:
      result.add ": the data is empty"
    else:
      result.add ": this is " & $format

func describe*(picture: JpegPicture): string =
  ## Describes the status and names a recognized format when it is refused as non-JPEG.
  describe(picture.status, picture.info.format)

func describe*(r: JpegResult): string =
  ## Describes the status and names a recognized format when it is refused as non-JPEG.
  describe(r.status, r.info.format)

func ok*(r: JpegResult): bool {.inline.} =
  ## True for `jsOk`, including a successful header peek or an incomplete progressive script.
  r.status == jsOk

func ok*(status: JpegStatus): bool {.inline.} =
  ## True for `jsOk`.
  status == jsOk

func ok*(picture: JpegPicture): bool {.inline.} =
  ## True for `jsOk`. A picture that is not ok may still have pixels, for
  ## example from a cut or damaged file.
  picture.status == jsOk

func outputChannels*(info: JpegInfo, output: JpegOutput): int =
  ## Samples per pixel of `output` for this stream, 0 when the combination is
  ## impossible: `joCmyk` needs four components, and two components give only
  ## `joStored` and `joGrey`.
  case output
  of joStored:
    info.components
  of joGrey:
    1
  of joRgb, joBgr:
    if info.components == 2: 0 else: 3
  of joRgba, joBgra:
    if info.components == 2: 0 else: 4
  of joCmyk:
    if info.components == 4: 4 else: 0
