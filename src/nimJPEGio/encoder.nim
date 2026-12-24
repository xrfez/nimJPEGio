## Baseline JPEG encoding from interleaved rows.

import
  ./[bitwriter, downsampling, fdct, huffcode, input, quant, scanwriter, segments, types]

{.push raises: [].}

const BaselineColours = {jcGrey, jcYCbCr, jcRgb, jcCmyk}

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

func planEncoding(
    opts: JpegEncodeOptions, width, height, available, prefix: int, p: var EncodePlan
): JpegStatus =
  let colour = storedColour(opts)
  var density: JfifDensity
  if colour notin BaselineColours:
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
      blocks = across * down * (cols * lines div 64 + frame.count - 1)
      workspace =
        blocks * sizeof(QuantizedBlock) + padded * lines * frame.count +
        sizeof(JpegEncoder)
      # The block reserve covers stuffing and restarts. Built-in markers fit in 2 KiB.
      output = blocks * BlockReserve + 2048
    if stride < rowBytes:
      result = jsBadSize
    # Subtract metadata from the remaining output capacity to avoid overflowing int.
    elif workspace > high(int) - prefix or
        output > high(int) - prefix - opts.segments.len:
      result = jsTooLarge
    # Divide the remaining capacity so even a stride of high(int) cannot overflow.
    elif available < rowBytes or (int64(available) - rowBytes) div stride < height - 1:
      result = jsBufferSize
    else:
      let adobe = colour in {jcRgb, jcCmyk} and not opts.sharedTables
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

proc prepare(enc: var JpegEncoder, p: EncodePlan, quality: int) =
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

    case p.frame.count
    of 1:
      greyRow(src(), row(0), p.width, p.padded)
    of 4:
      cmykRow(src(), row(0), row(1), row(2), row(3), p.width, p.padded, p.invert)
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

proc transform(
    rows: openArray[byte], stride, pos: int, q: Quantiser, dest: var QuantizedBlock
) =
  var data: array[64, int32]
  for y in 0 ..< 8:
    for x in 0 ..< 8:
      data[y * 8 + x] = int32(rows[pos + y * stride + x]) - 128
  fdct(data)
  q.quantise(data, dest)

proc coefficients(enc: var JpegEncoder, pixels: openArray[byte], p: EncodePlan) =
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
        let row = (by - first) * 8 * stride
        for x in 0 ..< cols:
          let index = int(int64(by) * (stride div 8) + x)
          transform(
            enc.rows[i],
            stride,
            row + x * 8,
            enc.quantisers[slot],
            enc.components[i].blocks[index],
          )

func tableSlots(p: EncodePlan): int {.inline.} =
  if p.colour == jcYCbCr: 2 else: 1

proc huffmanTables(enc: var JpegEncoder, p: EncodePlan, mode: JpegHuffman) =
  case mode
  of jhStandard:
    enc.specs[hcDc] = [AnnexKLumaDc, AnnexKChromaDc]
    enc.specs[hcAc] = [AnnexKLumaAc, AnnexKChromaAc]
  of jhOptimised:
    let counted = countScan(
      enc.components.toOpenArray(0, p.frame.count - 1),
      p.width,
      p.height,
      p.restart,
      enc.counts,
    )
    assert counted
    for slot in 0 ..< p.tableSlots:
      for kind in HuffClass:
        enc.specs[kind][slot] = optimalSpec(enc.counts[kind][slot])
  for slot in 0 ..< p.tableSlots:
    for kind in HuffClass:
      let valid = buildCodes(enc.specs[kind][slot], enc.codes[kind][slot])
      assert valid

proc emit(
    enc: JpegEncoder, p: EncodePlan, opts: JpegEncodeOptions, dst: var seq[byte]
) =
  let metadataLen = opts.segments.len
  dst.writeSoi()
  if not opts.sharedTables:
    if p.adobe:
      dst.writeApp14(false)
    else:
      dst.writeApp0(p.density)
    if opts.segments.len == metadataLen:
      dst.add opts.segments
    else:
      # When dst is opts.segments, the new headers follow the original metadata.
      dst.add dst[0 ..< metadataLen]
    for slot in 0 ..< p.tableSlots:
      dst.writeDqt(TableSlot(slot), enc.steps[slot])
  dst.writeSof0(uint16(p.width), uint16(p.height), p.frame)
  if not opts.sharedTables or opts.huffman == jhOptimised:
    for slot in 0 ..< p.tableSlots:
      for kind in HuffClass:
        dst.writeDht(kind, TableSlot(slot), enc.specs[kind][slot])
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
  dst.writeEoi()

proc encodeJpeg*(
    enc: var JpegEncoder,
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends a baseline JPEG from grey, RGB, RGBA or CMYK rows. Alpha is discarded.
  ## Stored RGB and CMYK use full-size components and Adobe transform 0 in
  ## complete streams. CMYK input is ink amounts, with zero meaning no ink.
  ## By default it is stored inverted when the Adobe marker is present.
  ## In 4:2:0, padding below the image repeats the last downsampled chroma row.
  ## By default the Huffman tables come from this picture. Use `jhStandard`
  ## for the Annex K tables without a counting pass.
  ## With `sharedTables`, supply the decoder with the tables produced by
  ## `writeJpegTables` from the same options. The tables depend only on quality,
  ## whether the model is YCbCr, and the Huffman choice. A different quality
  ## gives wrong colours that no status reports. Restart markers stay in the image.
  ## Complete streams write `opts.segments` after JFIF or Adobe and before the
  ## quantisation tables. Grey and YCbCr write the rounded `opts.density` in JFIF.
  ## Returns `jsBadMetadata` for invalid density or segment bytes, a nondefault
  ## density with stored RGB or CMYK, or metadata incompatible with `sharedTables`.
  ## All pixels are read before `dst` grows, so they may be a view of `dst`.
  ## On failure `dst` is unchanged. Returns `jsBadSize` for nonpositive sides
  ## or a nonzero stride shorter than a row, `jsBufferSize` for short input,
  ## `jsTooLarge` for sides above 65535 or sizes that cannot fit in an int,
  ## and `jsBadColour` for unsupported layouts or stored colour models.
  var p: EncodePlan
  result = planEncoding(opts, width, height, pixels.len, dst.len, p)
  if result == jsOk:
    enc.prepare(p, opts.quality)
    enc.coefficients(pixels, p)
    enc.huffmanTables(p, opts.huffman)
    enc.emit(p, opts, dst)

proc encodeJpeg*(
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    opts: JpegEncodeOptions = JpegEncodeOptions(),
): JpegStatus =
  ## Appends a baseline JPEG using a temporary workspace. The overload with
  ## a `JpegEncoder` has the same input, aliasing and status rules.
  var enc: JpegEncoder
  result = encodeJpeg(enc, pixels, width, height, dst, opts)

proc writeJpegTables*(opts: JpegEncodeOptions, dst: var seq[byte]): JpegStatus =
  ## Appends a tables-only stream for images encoded with `sharedTables`.
  ## Quantisation tables are always shared. With `jhStandard` the stream
  ## includes the Huffman tables too. Only YCbCr uses a second table slot.
  ## Applies the same density and segment rules as `encodeJpeg`. Valid metadata
  ## options affect only image streams. Returns `jsBadColour` for unsupported
  ## layouts or stored colour models and `jsBadMetadata` for refused metadata.
  ## On failure `dst` is unchanged.
  if storedColour(opts) notin BaselineColours:
    result = jsBadColour
  else:
    result = segments.writeJpegTables(opts, dst)
