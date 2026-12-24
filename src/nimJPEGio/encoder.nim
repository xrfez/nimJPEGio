## Baseline and progressive JPEG encoding from interleaved rows.

import std/importutils
from ./tables import Zigzag, huffmanSpec
import
  ./[
    bitwriter, downsampling, encodeoptions, fdct, huffcode, input, progwriter, quant,
    scanwriter, segments, types,
  ]

{.push raises: [].}

privateAccess(JpegTables)

type
  JpegEncoder* = object
    ## Reusable workspace for one thread. It keeps about two bytes per stored
    ## sample of the largest picture so far (chroma at its reduced size). After
    ## growing for a larger picture it can hold up to twice that, and the old
    ## store too while it grows; a fresh `JpegEncoder()` holds no spare.
    ## Reset with `JpegEncoder()` to release storage.
    components: array[4, ScanComponent]
    rows: array[4, seq[byte]]
    steps: array[2, array[64, byte]]
    quantisers: array[2, Quantiser]
    specs: array[HuffClass, array[2, HuffSpec]]
    counts: ScanCounts
    codes: ScanCodes

  EncodePlan = object
    frame: FrameComponents = FrameComponents(count: 1)
    colour: JpegColour
    width, height, rowBytes, stride: int
    padded, lines, mcuRows: int
    restart: uint16
    rgba, adobe, invert: bool
    density: JfifDensity

  ProgressiveScan = object
    first, last: int ## Inclusive indices of the components in scan order.
    ss, se, ah, al: int

  SharedHuffman = array[HuffClass, set[TableSlot]]

const AnnexKHuffman: array[HuffClass, array[2, HuffSpec]] =
  [[AnnexKLumaDc, AnnexKChromaDc], [AnnexKLumaAc, AnnexKChromaAc]]

func dcScan(count, ah, al: int): ProgressiveScan =
  ProgressiveScan(last: count - 1, ah: ah, al: al)

func acScan(component, ss, se, ah, al: int): ProgressiveScan =
  ProgressiveScan(first: component, last: component, ss: ss, se: se, ah: ah, al: al)

# libjpeg's default script for both four-component models.
const FourComponentScript = @[
  dcScan(4, 0, 1),
  acScan(0, 1, 5, 0, 2),
  acScan(1, 1, 5, 0, 2),
  acScan(2, 1, 5, 0, 2),
  acScan(3, 1, 5, 0, 2),
  acScan(0, 6, 63, 0, 2),
  acScan(1, 6, 63, 0, 2),
  acScan(2, 6, 63, 0, 2),
  acScan(3, 6, 63, 0, 2),
  acScan(0, 1, 63, 2, 1),
  acScan(1, 1, 63, 2, 1),
  acScan(2, 1, 63, 2, 1),
  acScan(3, 1, 63, 2, 1),
  dcScan(4, 1, 0),
  acScan(0, 1, 63, 1, 0),
  acScan(1, 1, 63, 1, 0),
  acScan(2, 1, 63, 1, 0),
  acScan(3, 1, 63, 1, 0),
]

const DefaultScripts: array[jcGrey .. jcYcck, seq[ProgressiveScan]] = [
  @[
    dcScan(1, 0, 1),
    acScan(0, 1, 5, 0, 2),
    acScan(0, 6, 63, 0, 2),
    acScan(0, 1, 63, 2, 1),
    dcScan(1, 1, 0),
    acScan(0, 1, 63, 1, 0),
  ],
  @[
    dcScan(3, 0, 1),
    acScan(0, 1, 5, 0, 2),
    acScan(2, 1, 63, 0, 1),
    acScan(1, 1, 63, 0, 1),
    acScan(0, 6, 63, 0, 2),
    acScan(0, 1, 63, 2, 1),
    dcScan(3, 1, 0),
    acScan(2, 1, 63, 1, 0),
    acScan(1, 1, 63, 1, 0),
    acScan(0, 1, 63, 1, 0),
  ],
  @[
    dcScan(3, 0, 1),
    acScan(0, 1, 5, 0, 2),
    acScan(1, 1, 5, 0, 2),
    acScan(2, 1, 5, 0, 2),
    acScan(0, 6, 63, 0, 2),
    acScan(1, 6, 63, 0, 2),
    acScan(2, 6, 63, 0, 2),
    acScan(0, 1, 63, 2, 1),
    acScan(1, 1, 63, 2, 1),
    acScan(2, 1, 63, 2, 1),
    dcScan(3, 1, 0),
    acScan(0, 1, 63, 1, 0),
    acScan(1, 1, 63, 1, 0),
    acScan(2, 1, 63, 1, 0),
  ],
  FourComponentScript,
  FourComponentScript,
]

func blocksPerMcu(frame: FrameComponents): int64 =
  result = 0
  for i in 0 ..< frame.count:
    let c = frame.entries[i]
    result += int64(c.hSamp) * int64(c.vSamp)

func holdsPicture(
    available: int, rowBytes, stride: int64, height: int, packed: bool
): bool =
  ## Whether `available` bytes are the input of a picture with these rows. Packed
  ## rows must fill it exactly; with a given stride more is allowed and the last
  ## row need not be padded.
  if packed:
    # Sides are at most 65535, so the product fits in an int64.
    result = int64(available) == rowBytes * height
  else:
    # Divide the remaining capacity so even a stride of high(int) cannot overflow.
    result =
      available >= rowBytes and (int64(available) - rowBytes) div stride >= height - 1

func planEncoding(
    opts: JpegEncodeOptions, width, height, available, prefix: int, p: var EncodePlan
): JpegStatus =
  let colour = storedColour(opts)
  var density: JfifDensity
  if colour == jcDefault:
    result = jsBadColour
  elif min(width, height) <= 0:
    result = jsBadSize
  elif max(width, height) > 65535:
    result = jsTooLarge
  elif planMetadata(opts, colour, density) != jsOk:
    result = jsBadMetadata
  else:
    let
      frame = frameComponents(colour, opts.subsampling)
      first = frame.entries[0]
      cols = 8 * int64(first.hSamp)
      lines = 8 * int64(first.vSamp)
      across = (int64(width) + cols - 1) div cols
      down = (int64(height) + lines - 1) div lines
      padded = across * cols
      channels = [1, 3, 4, 4][ord(opts.layout)]
      rowBytes = int64(width) * channels
      stride =
        if opts.stride == 0:
          rowBytes
        else:
          int64(opts.stride)
      blocks = across * down * blocksPerMcu(frame)
      workspace =
        blocks * sizeof(QuantizedBlock) + padded * lines * frame.count +
        sizeof(JpegEncoder)
      output =
        if opts.progressive:
          # Each padded block can be visited by at most two DC and four AC scans.
          # Charge each visit a full writable block reserve (including stuffing and
          # any buffered EOB bits) and up to four bytes for a padded restart marker.
          # Up to 18 DHTs of 277 bytes, 18 SOSs of 16 bytes and the other headers
          # fit in 6 KiB. Metadata is budgeted separately below.
          blocks * 6 * (BlockReserve + 4) + 6144
        else:
          # The block reserve covers stuffing and restarts. Built-in markers fit in 2 KiB.
          blocks * BlockReserve + 2048
    if stride < rowBytes:
      result = jsBadSize
    # Subtract metadata from the remaining output capacity to avoid overflowing int.
    elif workspace > high(int) - prefix or
        output > high(int) - prefix - opts.segments.len:
      result = jsTooLarge
    elif not holdsPicture(available, rowBytes, stride, height, opts.stride == 0):
      result = jsBufferSize
    else:
      let adobe = colour in {jcRgb, jcCmyk, jcYcck} and not opts.sharedTables
      p = EncodePlan(
        frame: frame,
        colour: colour,
        width: width,
        height: height,
        rowBytes: int(rowBytes),
        stride: int(stride),
        padded: int(padded),
        lines: int(lines),
        mcuRows: int(down),
        restart: uint16(clamp(opts.restartInterval, 0, 65535)),
        density: density,
        rgba: opts.layout == jlRgba,
        adobe: adobe,
        invert:
          case opts.inverted
          of jiAuto: adobe
          of jiYes: true
          of jiNo: false
        ,
      )
      result = jsOk

proc prepareWorkspace(enc: var JpegEncoder, p: EncodePlan) =
  for i in 0 ..< p.frame.count:
    let
      c = p.frame.entries[i]
      h = int(p.frame.entries[0].hSamp) div int(c.hSamp)
      stride = p.padded div h
      blocks = int64(stride div 8) * int64(p.mcuRows) * int64(c.vSamp)
    enc.components[i].hSamp = int(c.hSamp)
    enc.components[i].vSamp = int(c.vSamp)
    enc.components[i].table = int(c.table)
    enc.components[i].blocks.setLen(int(blocks))
    enc.rows[i].setLen(int(int64(p.padded) * p.lines))

proc prepareQuantisers(enc: var JpegEncoder, quality: int) =
  enc.steps[0] = scaleQuantTable(AnnexKLumaQuant, quality)
  enc.steps[1] = scaleQuantTable(AnnexKChromaQuant, quality)
  for slot in 0 .. 1:
    enc.quantisers[slot] = initQuantiser(enc.steps[slot])

proc readRows(enc: var JpegEncoder, pixels: openArray[byte], p: EncodePlan, my: int) =
  for line in 0 ..< p.lines:
    let
      y = min(my * p.lines + line, p.height - 1)
      start = int(int64(y) * p.stride)
      pos = line * p.padded
    template row(i: int): untyped =
      enc.rows[i].toOpenArray(pos, pos + p.padded - 1)

    template src(): untyped =
      pixels.toOpenArray(start, start + p.rowBytes - 1)

    case p.colour
    of jcGrey:
      greyRow(src(), row(0), p.width, p.padded)
    of jcCmyk:
      cmykRow(src(), row(0), row(1), row(2), row(3), p.width, p.padded, p.invert)
    of jcYcck:
      ycckRow(src(), row(0), row(1), row(2), row(3), p.width, p.padded, p.invert)
    else:
      rgbRow(
        src(), row(0), row(1), row(2), p.width, p.padded, p.rgba, p.colour == jcYCbCr
      )

proc reduceChroma(rows: var openArray[byte], padded, lines, visibleLines: int) =
  # Compact in place. Each average consumes its source pair before writing,
  # and the next pair (or pair of rows) is always beyond the output.
  let
    n = padded div 2
    step = lines div 8
    visible = (visibleLines + step - 1) div step
  for y in 0 ..< visible:
    let pos = y * step * padded
    template src(offset: int): untyped =
      rows.toOpenArray(pos + offset, pos + offset + padded - 1)

    template dst(): untyped =
      rows.toOpenArray(y * n, (y + 1) * n - 1)

    if lines == 16:
      h2v2(src(0), src(padded), dst(), n)
    else:
      h2v1(src(0), dst(), n)

  # Extend chroma below the picture by repeating the last averaged row.
  let last = (visible - 1) * n
  for y in visible ..< 8:
    let pos = y * n
    for x in 0 ..< n:
      rows[pos + x] = rows[last + x]

proc transformRow[Q: Quantiser | WideQuantiser](
    rows: openArray[byte], stride, start: int, q: Q, dest: var openArray[QuantizedBlock]
) =
  ## Fills `dest` from the blocks side by side in the eight lines of `stride`
  ## samples that begin at `start`.
  # The one test for the unchecked load below. The quotients cannot overflow, and
  # with a block to fill they leave 8 <= 8 * dest.len <= stride and
  # start + 8 * stride <= rows.len. As 8 * i + x < 8 * dest.len <= stride, every
  # index lies in start ..< start + 8 * stride. A sample less 128 fits an int32.
  if start < 0 or stride div 8 < dest.len or (rows.len - start) div 8 < stride:
    raise newException(IndexDefect, "blocks outside the component rows")
  var data: array[64, int32]
  for i in 0 ..< dest.len:
    when not defined(jpegChecked):
      {.push boundChecks: off, overflowChecks: off.}
    for y in 0 ..< 8:
      for x in 0 ..< 8:
        data[y * 8 + x] = int32(rows[start + y * stride + 8 * i + x]) - 128
    when not defined(jpegChecked):
      {.pop.}
    fdct(data)
    q.quantise(data, dest[i])

proc coefficients[Q: Quantiser | WideQuantiser](
    enc: var JpegEncoder,
    pixels: openArray[byte],
    p: EncodePlan,
    quantisers: array[2, Q],
) =
  for my in 0 ..< p.mcuRows:
    enc.readRows(pixels, p, my)
    let visibleLines = min(p.lines, p.height - my * p.lines)
    for i in 0 ..< p.frame.count:
      let
        h = enc.components[0].hSamp div enc.components[i].hSamp
        v = enc.components[0].vSamp div enc.components[i].vSamp
        stride = p.padded div h
        slot = enc.components[i].table
        # The scan supplies dummy blocks beyond the visible block grid.
        cols = (p.width + 8 * h - 1) div (8 * h)
        first = my * enc.components[i].vSamp
        past = min(first + enc.components[i].vSamp, (p.height + 8 * v - 1) div (8 * v))
      if h == 2:
        reduceChroma(enc.rows[i], p.padded, p.lines, visibleLines)
      for by in first ..< past:
        let index = int(int64(by) * (stride div 8))
        transformRow(
          enc.rows[i],
          stride,
          (by - first) * 8 * stride,
          quantisers[slot],
          enc.components[i].blocks.toOpenArray(index, index + cols - 1),
        )

func tableSlots(p: EncodePlan): int {.inline.} =
  if p.colour.hasChroma: 2 else: 1

proc countBaseline(enc: var JpegEncoder, p: EncodePlan) =
  let counted = countScan(
    enc.components.toOpenArray(0, p.frame.count - 1),
    p.width,
    p.height,
    p.restart,
    enc.counts,
  )
  assert counted

proc huffmanTables(enc: var JpegEncoder, p: EncodePlan, mode: JpegHuffman) =
  case mode
  of jhStandard:
    enc.specs = AnnexKHuffman
  of jhOptimised:
    enc.countBaseline(p)
    for slot in 0 ..< p.tableSlots:
      for kind in HuffClass:
        enc.specs[kind][slot] = optimalSpec(enc.counts[kind][slot])
  for slot in 0 ..< p.tableSlots:
    for kind in HuffClass:
      let valid = buildCodes(enc.specs[kind][slot], enc.codes[kind][slot])
      assert valid

func covers(codes: HuffCodes, counts: array[257, int64]): bool =
  for symbol in low(byte) .. high(byte):
    if counts[symbol] != 0 and codes[symbol].length == 0:
      return false
  result = true

proc loadCallerQuantisation(
    tables: JpegTables,
    p: EncodePlan,
    progressive: bool,
    steps: var array[2, WideQuantiser],
    wide: var bool,
): JpegStatus =
  for slot in 0 ..< p.tableSlots:
    if not tables.hasQuant[slot]:
      return jsMissingTable
    let wideSlot = tables.wideQuant[slot]
    if wideSlot and not progressive:
      return jsBadTable
    wide = wide or wideSlot
    let limit =
      if wideSlot:
        high(uint16)
      else:
        uint16(high(byte))
    for k, i in Zigzag:
      let step = tables.quant[slot][k]
      if step notin 1'u16 .. limit:
        return jsBadTable
      steps[slot][i] = step
  result = jsOk

proc loadCallerHuffman(
    enc: var JpegEncoder,
    tables: JpegTables,
    p: EncodePlan,
    progressive: bool,
    shared: var SharedHuffman,
): JpegStatus =
  var
    supplied = 0
    hasHuffman = false
    annexK = true
  let required = p.tableSlots
  for slot in 0 ..< tables.dc.len:
    for kind in HuffClass:
      let h =
        if kind == hcDc:
          tables.dc[slot]
        else:
          tables.ac[slot]
      if h.valid:
        hasHuffman = true
        if slot < required:
          var spec: HuffSpec
          if not huffmanSpec(h, spec) or not buildCodes(spec, enc.codes[kind][slot]):
            return jsBadTable
          shared[kind].incl TableSlot(slot)
          inc supplied
          annexK = annexK and spec == AnnexKHuffman[kind][slot]
  if hasHuffman and supplied != 2 * required:
    result = jsMissingTable
  else:
    # Match the ordinary progressive writer for the Annex K tables from
    # writeJpegTables. They lack the progressive end-of-band run codes.
    if progressive and annexK:
      shared = default(SharedHuffman)
    result = jsOk

proc replaceBaselineTables(
    enc: var JpegEncoder, p: EncodePlan, shared: var SharedHuffman
) =
  enc.countBaseline(p)
  for i in 0 ..< p.tableSlots:
    let slot = TableSlot(i)
    for kind in HuffClass:
      if slot notin shared[kind] or not enc.codes[kind][i].covers(enc.counts[kind][i]):
        shared[kind].excl slot
        enc.specs[kind][i] = optimalSpec(enc.counts[kind][i])
        let valid = buildCodes(enc.specs[kind][i], enc.codes[kind][i])
        assert valid

proc emitHeaders(
    enc: JpegEncoder, p: EncodePlan, opts: JpegEncodeOptions, dst: var seq[byte]
) =
  let metadataLen = opts.segments.len
  dst.writeSoi()
  if not opts.sharedTables:
    if p.adobe:
      dst.writeApp14(p.colour == jcYcck)
    else:
      dst.writeApp0(p.density)
    if opts.segments.len == metadataLen:
      dst.add opts.segments
    else:
      # When dst is opts.segments, the new headers follow the original metadata.
      dst.add dst[0 ..< metadataLen]
    for slot in 0 ..< p.tableSlots:
      dst.writeDqt(TableSlot(slot), enc.steps[slot])

proc emitBaseline(
    enc: JpegEncoder, p: EncodePlan, shared: SharedHuffman, dst: var seq[byte]
) =
  dst.writeSof0(uint16(p.width), uint16(p.height), p.frame)
  for i in 0 ..< p.tableSlots:
    let slot = TableSlot(i)
    for kind in HuffClass:
      if slot notin shared[kind]:
        dst.writeDht(kind, slot, enc.specs[kind][i])
  if p.restart != 0:
    dst.writeDri(p.restart)
  dst.writeSos(p.frame)
  # The frame fixes the grid, and the transform bounds DC differences to
  # category 11 and AC values to category 10, all covered by the tables.
  let written = writeScan(
    dst,
    enc.components.toOpenArray(0, p.frame.count - 1),
    p.width,
    p.height,
    p.restart,
    enc.codes,
  )
  assert written

proc emitProgressive(
    enc: var JpegEncoder,
    p: EncodePlan,
    dst: var seq[byte],
    shared: SharedHuffman = default(SharedHuffman),
) =
  let frame = ScanFrame(
    width: p.width,
    height: p.height,
    hMax: int(p.frame.entries[0].hSamp),
    vMax: int(p.frame.entries[0].vSamp),
  )
  var resident = shared
  dst.writeSof2(uint16(p.width), uint16(p.height), p.frame)
  for i, scan in DefaultScripts[p.colour]:
    template components(): untyped =
      enc.components.toOpenArray(scan.first, scan.last)

    if scan.ss != 0 or scan.ah == 0:
      let counted = countProgressiveScan(
        components, frame, p.restart, scan.ss, scan.se, scan.ah, scan.al, enc.counts
      )
      assert counted
      let kind = if scan.ss == 0: hcDc else: hcAc
      var slots: set[TableSlot] = {}
      for i in scan.first .. scan.last:
        slots.incl p.frame.entries[i].table
      for slot in slots:
        let i = int(slot)
        if slot notin resident[kind] or
            not enc.codes[kind][i].covers(enc.counts[kind][i]):
          # A DHT replaces the caller's definition for all later scans too.
          resident[kind].excl slot
          let spec = optimalSpec(enc.counts[kind][i])
          let valid = buildCodes(spec, enc.codes[kind][i])
          assert valid
          dst.writeDht(kind, slot, spec)
    if i == 0 and p.restart != 0:
      dst.writeDri(p.restart)
    dst.writeProgressiveSos(
      p.frame.entries.toOpenArray(scan.first, scan.last),
      byte(scan.ss),
      byte(scan.se),
      byte(scan.ah),
      byte(scan.al),
    )
    let written = writeProgressiveScan(
      dst, components, frame, p.restart, scan.ss, scan.se, scan.ah, scan.al, enc.codes
    )
    assert written

proc encodePlanned(
    enc: var JpegEncoder,
    pixels: openArray[byte],
    p: EncodePlan,
    opts: JpegEncodeOptions,
    dst: var seq[byte],
) =
  enc.prepareWorkspace(p)
  enc.prepareQuantisers(opts.quality)
  enc.coefficients(pixels, p, enc.quantisers)
  enc.emitHeaders(p, opts, dst)
  if opts.progressive:
    enc.emitProgressive(p, dst)
  else:
    enc.huffmanTables(p, opts.huffman)
    let shared: SharedHuffman =
      if opts.sharedTables and opts.huffman == jhStandard:
        [{TableSlot(0), TableSlot(1)}, {TableSlot(0), TableSlot(1)}]
      else:
        default(SharedHuffman)
    enc.emitBaseline(p, shared, dst)
  dst.writeEoi()

proc encodeJpeg*(
    enc: var JpegEncoder,
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends a JPEG from grey, RGB, RGBA or CMYK rows. Alpha is discarded.
  ## Stored RGB and CMYK use full-size components and Adobe transform 0 in
  ## complete streams. CMYK input is ink amounts, with zero meaning no ink.
  ## Explicit `colour: jcYcck` subsamples the colour and writes Adobe transform 2
  ## in complete streams. By default both CMYK models use inverted ink when
  ## the Adobe marker is present.
  ## In 4:2:0, padding below the image repeats the last downsampled chroma row.
  ## Baseline uses picture-specific Huffman tables by default. Use `jhStandard`
  ## for the Annex K tables without a counting pass. With `progressive`, libjpeg's
  ## default script counts and encodes each Huffman-coded scan separately, ignoring
  ## `huffman` and reusing the same coefficient store. DC refinement writes raw
  ## bits and needs no Huffman table. For a 200 × 150 RGB
  ## checkerboard (3 × 5 pixel cells, quality 75, 4:2:0), progressive took 1.40 ms
  ## and wrote 16,054 bytes. Optimised baseline took 0.81 ms and wrote 16,403 bytes.
  ## Times are medians per image in a Linux x86-64 release build with workspace reuse.
  ## With `sharedTables`, supply the decoder with the tables produced by
  ## `writeJpegTables` from the same options. The tables depend only on quality,
  ## whether the model uses chroma tables, and the Huffman choice. A different quality
  ## gives wrong colours that no status reports. Progressive images carry their
  ## Huffman tables and share quantisation tables. Restart markers stay in the image.
  ## Complete streams write `opts.segments` after JFIF or Adobe and before the
  ## quantisation tables. Grey and YCbCr write the rounded `opts.density` in JFIF.
  ## Returns `jsBadMetadata` for invalid density or segment bytes, a nondefault
  ## density with stored RGB, CMYK or YCCK, or metadata incompatible with `sharedTables`.
  ## With `opts.stride` 0, `pixels` must hold exactly width * height * channels
  ## bytes: a longer buffer is often a picture of another layout, which would be
  ## written skewed. Pass part of a larger buffer as a view (`toOpenArray`). With
  ## a stride, `pixels` needs at least the rows, the last one not necessarily
  ## padded.
  ## All pixels are read before `dst` grows, so they may be a view of `dst`.
  ## On failure `dst` is unchanged. Returns `jsBadSize` for nonpositive sides
  ## or a nonzero stride shorter than a row, `jsBufferSize` for input of the
  ## wrong length (see above),
  ## `jsTooLarge` for sides above 65535 or sizes that cannot fit in an int,
  ## and `jsBadColour` for unsupported layouts or stored colour models.
  var p: EncodePlan
  result = planEncoding(opts, width, height, pixels.len, dst.len, p)
  if result == jsOk:
    enc.encodePlanned(pixels, p, opts, dst)

proc encodeJpeg*(
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends a JPEG using a temporary workspace. The overload with
  ## a `JpegEncoder` has the same input, aliasing and status rules.
  var enc: JpegEncoder
  result = encodeJpeg(enc, pixels, width, height, dst, opts)

proc encodeJpeg*(
    enc: var JpegEncoder,
    pixels: openArray[byte],
    width, height: int,
    tables: JpegTables,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends an abbreviated image that uses quantisation tables from `tables`.
  ## Supply the same tables when decoding. The image omits APP, COM and DQT
  ## markers, and follows the shared-table rules for density and ink inversion.
  ## The `quality`, `huffman` and `sharedTables` options do not affect this overload.
  ##
  ## The encoder uses the supplied Huffman tables and writes local definitions
  ## for any table without a needed code. When no Huffman tables are supplied,
  ## the image carries optimised tables. Progressive images also use local
  ## definitions when given the standard Annex K set.
  ##
  ## Returns `jsMissingTable` for undefined quantisation slots or an incomplete
  ## set of Huffman tables for the stored model, and `jsBadTable` for invalid
  ## tables or a 16-bit quantisation table in a baseline image. Cb and Cr use
  ## slot 1 at any sampling. Other components use slot 0.
  ## The ordinary overload's input, aliasing and other status rules apply.
  ## On any failure `dst` is unchanged.
  var
    p: EncodePlan
    opts = opts
    steps: array[2, WideQuantiser]
    wide: bool
    shared: SharedHuffman
  opts.sharedTables = true
  result = planEncoding(opts, width, height, pixels.len, dst.len, p)
  if result == jsOk:
    result = loadCallerQuantisation(tables, p, opts.progressive, steps, wide)
  if result == jsOk:
    result = enc.loadCallerHuffman(tables, p, opts.progressive, shared)
  if result == jsOk:
    enc.prepareWorkspace(p)
    if wide:
      enc.coefficients(pixels, p, steps)
    else:
      for slot in 0 ..< p.tableSlots:
        for i, step in steps[slot]:
          enc.steps[slot][i] = byte(step)
        enc.quantisers[slot] = initQuantiser(enc.steps[slot])
      enc.coefficients(pixels, p, enc.quantisers)
    dst.writeSoi()
    if opts.progressive:
      enc.emitProgressive(p, dst, shared)
    else:
      enc.replaceBaselineTables(p, shared)
      enc.emitBaseline(p, shared, dst)
    dst.writeEoi()

func pictureLayout(picture: JpegPicture, layout: var JpegLayout): JpegStatus =
  ## The input layout of the picture's samples, checked against its channels.
  result = jsOk
  case picture.output
  of joStored:
    # Stored output can be written back only as grey.
    if picture.channels in {3, 4}:
      result = jsBadColour
    else:
      layout = jlGrey
  of joGrey:
    layout = jlGrey
  of joRgb:
    layout = jlRgb
  of joRgba:
    layout = jlRgba
  of joCmyk:
    layout = jlCmyk
  if result == jsOk and picture.channels != [1, 3, 4, 4][ord(layout)]:
    result = jsBadSize

proc encodeJpeg*(
    picture: JpegPicture,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends a JPEG of a picture from `readJpeg` or `decodeJpeg`. Its width,
  ## height, `output` and `channels` say what `pixels` holds: `opts.layout` and
  ## `opts.stride` are not looked at. The other options act as in the call for a
  ## buffer of pixels.
  ## A picture that is not `ok` but has all its pixels (a cut or damaged file) is
  ## written like any other and gives `jsOk`, so check `picture.ok` first.
  ## For `joCmyk`, `picture.inverted` sets the input ink convention and
  ## `opts.inverted` controls how the new JPEG stores the inks.
  ## The orientation is not applied: pass `upright(picture)` to keep the displayed
  ## orientation. Metadata is not copied (see `copySegments`).
  ## Writes single-component `joStored` pictures as grey and returns
  ## `jsBadColour` for three or four stored components. Decode colour input as
  ## `joRgb` or `joCmyk` to write it back.
  ## On failure `dst` is unchanged. Returns `jsBadSize` for nonpositive sides or
  ## channels that do not fit `output`, `jsBufferSize` unless `pixels` holds
  ## exactly width * height * channels bytes, and otherwise what the call for a
  ## buffer of pixels returns.
  var used = opts
  used.stride = 0
  result = pictureLayout(picture, used.layout)
  if result == jsOk:
    var p: EncodePlan
    result =
      planEncoding(used, picture.width, picture.height, picture.pixels.len, dst.len, p)
    if result == jsOk:
      # Inverted samples need one flip more or less than ink amounts to be stored
      # as `opts.inverted` asks. Only CMYK input reads `p.invert`.
      if picture.inverted:
        p.invert = not p.invert
      var enc: JpegEncoder
      enc.encodePlanned(picture.pixels, p, used, dst)

proc writeJpegTables*(opts: JpegEncodeOptions, dst: var seq[byte]): JpegStatus =
  ## Appends a tables-only stream for images encoded with `sharedTables`.
  ## Quantisation tables are always shared. With `jhStandard` the stream
  ## includes the Huffman tables too. YCbCr and YCCK use a second table slot.
  ## The stream follows the Huffman choice in both encoding modes.
  ## Applies the same density and segment rules as `encodeJpeg`. Valid metadata
  ## options affect only image streams. Returns `jsBadColour` for unsupported
  ## layouts or stored colour models and `jsBadMetadata` for refused metadata.
  ## On failure `dst` is unchanged.
  result = segments.writeJpegTables(opts, dst)
