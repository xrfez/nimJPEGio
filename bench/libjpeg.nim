## Loads the libjpeg v62 memory API for benchmarks and file comparison.
## A libjpeg error prints its message and ends the program via the standard error handler.

import std/[dynlib, os]

type
  ColorSpace = distinct cint
  DctMethod = distinct cint

  # LP64 layouts from jpeglib.h for JPEG_LIB_VERSION 62. The Create calls check
  # the full object sizes. Only fields used by the wrappers are named.
  ErrorMgr = object
    storage: array[21, uint64]

  Decompress = object
    err: ptr ErrorMgr
    commonAndSource: array[40, byte]
    imageFields: array[12, byte]
    jpegColorSpace, outColorSpace: ColorSpace
    scaleNum, scaleDenom: cuint
    gammaAndMode: array[20, byte]
    dctMethod: DctMethod
    fancyUpsampling: cint
    blockSmoothing: cint
    remainingOptions: array[28, byte]
    outputWidth, outputHeight: cuint
    outColorComponents: cint
    outputComponents: cint
    remaining: array[480, byte]

  Component = object
    id, index: cint
    hSampFactor, vSampFactor: cint

  Compress = object
    err: ptr ErrorMgr
    commonAndDestination: array[40, byte]
    imageWidth, imageHeight: cuint
    inputComponents: cint
    inColorSpace: ColorSpace
    jpegFields: array[24, byte]
    compInfo: ptr Component
    tablesAndScan: array[168, byte]
    optimizeCoding: cint
    remaining: array[252, byte]

  Api = object
    jpeg_std_error: proc(err: ptr ErrorMgr): ptr ErrorMgr {.cdecl.}
    jpeg_CreateDecompress:
      proc(d: ptr Decompress, version: cint, size: csize_t) {.cdecl.}
    jpeg_destroy_decompress: proc(d: ptr Decompress) {.cdecl.}
    jpeg_mem_src: proc(d: ptr Decompress, data: ptr byte, size: culong) {.cdecl.}
    jpeg_read_header: proc(d: ptr Decompress, requireImage: cint): cint {.cdecl.}
    jpeg_start_decompress: proc(d: ptr Decompress): cint {.cdecl.}
    jpeg_read_scanlines:
      proc(d: ptr Decompress, rows: ptr ptr byte, count: cuint): cuint {.cdecl.}
    jpeg_finish_decompress: proc(d: ptr Decompress): cint {.cdecl.}
    jpeg_CreateCompress: proc(c: ptr Compress, version: cint, size: csize_t) {.cdecl.}
    jpeg_destroy_compress: proc(c: ptr Compress) {.cdecl.}
    jpeg_mem_dest: proc(c: ptr Compress, data: ptr ptr byte, size: ptr culong) {.cdecl.}
    jpeg_set_defaults: proc(c: ptr Compress) {.cdecl.}
    jpeg_set_quality: proc(c: ptr Compress, quality, forceBaseline: cint) {.cdecl.}
    jpeg_simple_progression: proc(c: ptr Compress) {.cdecl.}
    jpeg_start_compress: proc(c: ptr Compress, writeAllTables: cint) {.cdecl.}
    jpeg_write_scanlines:
      proc(c: ptr Compress, rows: ptr ptr byte, count: cuint): cuint {.cdecl.}
    jpeg_finish_compress: proc(c: ptr Compress) {.cdecl.}

  LibJpeg* = ref object
    ## Loaded v62 memory API. Keep it open for the lifetime of its workspaces.
    handle: LibHandle
    api: Api

  Decoder* = object ## Workspace kept at a stable address from open through close.
    err: ErrorMgr
    raw: Decompress

  StoredSize* = object
    ## Dimensions and interleaved components of libjpeg's unconverted output.
    width*: int ## Pixels per output row after scaling.
    height*: int ## Number of output rows after scaling.
    components*: int ## Interleaved samples per pixel.

  Encoder* = object ## Workspace and memory destination kept from open through close.
    err: ErrorMgr
    raw: Compress
    data: ptr byte
    capacity, size: culong

const
  JpegVersion = 62
  JcsGrayscale = ColorSpace(1)
  JcsRgb = ColorSpace(2)
  JcsExtRgba = ColorSpace(12)
  JdctIslow = DctMethod(0)
  DefaultLibrary = "libjpeg.so.62"

when sizeof(pointer) == 8 and sizeof(clong) == 8:
  static:
    doAssert sizeof(Decompress) == 632
    doAssert offsetOf(Decompress, jpegColorSpace) == 60
    doAssert offsetOf(Decompress, dctMethod) == 96
    doAssert offsetOf(Decompress, fancyUpsampling) == 100
    doAssert offsetOf(Decompress, blockSmoothing) == 104
    doAssert offsetOf(Decompress, outputWidth) == 136

proc malloc(size: csize_t): pointer {.importc, cdecl, header: "<stdlib.h>".}
proc free(data: pointer) {.importc, cdecl, header: "<stdlib.h>".}

proc load*(): LibJpeg =
  ## Loads the library named by LIBJPEG, or `libjpeg.so.62` when LIBJPEG is unset. That is
  ## the LP64 v62 name on Linux. On macOS the library is `libjpeg.62.dylib`, so set LIBJPEG
  ## to its full path. Returns nil if the library or its memory API is unavailable.
  result = nil
  when sizeof(pointer) == 8 and sizeof(clong) == 8:
    let handle = loadLib(getEnv("LIBJPEG", DefaultLibrary))
    if handle != nil:
      var api: Api
      var missing = false
      for name, entry in fieldPairs(api):
        entry = cast[typeof(entry)](symAddr(handle, name))
        missing = missing or entry == nil
      if missing:
        unloadLib(handle)
      else:
        result = LibJpeg(handle: handle, api: api)

proc close*(lib: LibJpeg) =
  ## Unloads the library after its workspaces have been closed. Accepts nil.
  if lib != nil:
    unloadLib(lib.handle)

proc open*(lib: LibJpeg, d: var Decoder) =
  ## Creates a decoder for a case.
  d.raw.err = lib.api.jpeg_std_error(addr d.err)
  lib.api.jpeg_CreateDecompress(addr d.raw, JpegVersion, csize_t(sizeof d.raw))

proc close*(lib: LibJpeg, d: var Decoder) =
  ## Releases the decoder.
  lib.api.jpeg_destroy_decompress(addr d.raw)

proc decodeStored*(
    lib: LibJpeg,
    jpeg: openArray[byte],
    denominator: cuint,
    onRow: proc(size: StoredSize, y: int, row: openArray[byte]),
    fancy = true,
): StoredSize =
  ## Decodes at 1/denominator with the accurate integer DCT, and with fancy
  ## upsampling or plain replication.
  ## Block smoothing is off, as in this library, which does not smooth a picture
  ## whose scans are not all there.
  ## Calls `onRow` with each borrowed row in the JPEG's colour space. Fatal
  ## errors use libjpeg's standard handler, which prints to stderr and exits.
  var d: Decoder
  lib.open(d)
  defer:
    lib.close(d)
  let raw = addr d.raw
  let source =
    if jpeg.len == 0:
      nil
    else:
      addr jpeg[0]
  lib.api.jpeg_mem_src(raw, source, culong(jpeg.len))
  discard lib.api.jpeg_read_header(raw, 1)
  raw.outColorSpace = raw.jpegColorSpace
  raw.scaleNum = 1
  raw.scaleDenom = denominator
  raw.dctMethod = JdctIslow
  raw.fancyUpsampling = cint(fancy)
  raw.blockSmoothing = 0
  discard lib.api.jpeg_start_decompress(raw)
  result = StoredSize(
    width: int(raw.outputWidth),
    height: int(raw.outputHeight),
    components: int(raw.outputComponents),
  )
  var row = newSeq[byte](result.width * result.components)
  for y in 0 ..< result.height:
    var scanline = addr row[0]
    discard lib.api.jpeg_read_scanlines(raw, addr scanline, 1)
    onRow(result, y, row)
  discard lib.api.jpeg_finish_decompress(raw)

proc decode*(
    lib: LibJpeg,
    d: var Decoder,
    jpeg: seq[byte],
    grey, rgba: bool,
    denominator: cuint,
    pixels: var seq[byte],
) =
  ## Decodes at 1/denominator scale into a reusable grey, RGB or turbo RGBA buffer.
  let raw = addr d.raw
  lib.api.jpeg_mem_src(raw, addr jpeg[0], culong(jpeg.len))
  discard lib.api.jpeg_read_header(raw, 1)
  raw.outColorSpace =
    if grey:
      JcsGrayscale
    elif rgba:
      JcsExtRgba
    else:
      JcsRgb
  raw.scaleNum = 1
  raw.scaleDenom = denominator
  discard lib.api.jpeg_start_decompress(raw)

  let stride = int(raw.outputWidth) * int(raw.outputComponents)
  pixels.setLen(stride * int(raw.outputHeight))
  for y in 0 ..< int(raw.outputHeight):
    var row = addr pixels[y * stride]
    discard lib.api.jpeg_read_scanlines(raw, addr row, 1)
  discard lib.api.jpeg_finish_decompress(raw)

proc decode*(
    lib: LibJpeg,
    d: var Decoder,
    jpeg: seq[byte],
    grey: bool,
    denominator: cuint,
    pixels: var seq[byte],
) =
  ## Decodes an in-memory JPEG at 1/denominator scale into a reusable buffer.
  lib.decode(d, jpeg, grey, false, denominator, pixels)

proc open*(lib: LibJpeg, c: var Encoder, capacity: int) =
  ## Creates an encoder and reserves capacity bytes for its memory destination.
  c.raw.err = lib.api.jpeg_std_error(addr c.err)
  lib.api.jpeg_CreateCompress(addr c.raw, JpegVersion, csize_t(sizeof c.raw))
  c.capacity = culong(capacity)
  # jpeg_mem_dest allocates its own initial buffer if this allocation fails.
  c.data = cast[ptr byte](malloc(csize_t(capacity)))

proc close*(lib: LibJpeg, c: var Encoder) =
  ## Releases the encoder and its last output buffer.
  lib.api.jpeg_destroy_compress(addr c.raw)
  free(c.data)

proc encode*(
    lib: LibJpeg,
    c: var Encoder,
    pixels: seq[byte],
    side, quality: int,
    lumaSampling: cint,
    optimise, progressive: bool,
) =
  ## Encodes an RGB square into the reusable memory destination, with the default
  ## scan script for progressive output.
  let raw = addr c.raw
  let previous = c.data
  c.size = c.capacity
  lib.api.jpeg_mem_dest(raw, addr c.data, addr c.size)
  raw.imageWidth = cuint(side)
  raw.imageHeight = cuint(side)
  raw.inputComponents = 3
  raw.inColorSpace = JcsRgb
  lib.api.jpeg_set_defaults(raw)
  lib.api.jpeg_set_quality(raw, cint(quality), 1)
  raw.compInfo.hSampFactor = lumaSampling
  raw.compInfo.vSampFactor = lumaSampling
  raw.optimizeCoding = cint(optimise)
  if progressive:
    lib.api.jpeg_simple_progression(raw)
  lib.api.jpeg_start_compress(raw, 1)
  let stride = side * 3
  for y in 0 ..< side:
    var row = addr pixels[y * stride]
    discard lib.api.jpeg_write_scanlines(raw, addr row, 1)
  lib.api.jpeg_finish_compress(raw)

  # A grown destination leaves the caller's original buffer for the caller to
  # free. Only the number of bytes written is known for the replacement.
  if c.data != previous:
    free(previous)
    c.capacity = c.size

proc encode*(
    lib: LibJpeg,
    c: var Encoder,
    pixels: seq[byte],
    side, quality: int,
    lumaSampling: cint,
    optimise: bool,
) =
  ## Encodes a sequential RGB square into the reusable memory destination.
  lib.encode(c, pixels, side, quality, lumaSampling, optimise, false)

func matches*(c: var Encoder, jpeg: seq[byte]): bool =
  ## Compares the last encoded file byte for byte with jpeg.
  c.size == culong(jpeg.len) and equalMem(c.data, addr jpeg[0], jpeg.len)
