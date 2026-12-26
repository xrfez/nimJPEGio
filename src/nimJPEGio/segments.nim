## JPEG encoding markers and standalone tables streams.

from std/math import round
from ./tables import Zigzag
from ./scanwriter import HuffClass, hcDc, hcAc
import ./[encodeoptions, huffcode, quant, segmentbuild, types]

{.push raises: [].}

type
  TableSlot* = range[0'u8 .. 3'u8] ## Identifier of a quantisation or Huffman table.

  FrameComponent* {.requiresInit.} = object
    ## Frame component. `FrameComponent(id: 1)` uses 1x1 sampling and table slot 0.
    id*: byte = 0
    hSamp*: range[1'u8 .. 4'u8] = 1
    vSamp*: range[1'u8 .. 4'u8] = 1
    table*: TableSlot = 0

  FrameComponents* = object ## Components in frame and interleaved scan order.
    count*: range[1 .. 4]
    # The initializer avoids an UnsafeDefault warning for FrameComponent.
    entries*: array[4, FrameComponent] = arrayWith(FrameComponent(), 4)

  JfifDensity* = tuple[x, y: uint16, unit: JpegDensityUnit]
    ## Density ready to write in JFIF.

const DefaultDensity = JpegEncodeOptions().density

func storedColour*(opts: JpegEncodeOptions): JpegColour =
  ## Resolves the default stored model. Returns `jcDefault` for an incompatible option.
  let allowed =
    case opts.layout
    of jlGrey:
      {jcGrey}
    of jlRgb, jlRgba, jlBgr, jlBgra:
      {jcYCbCr, jcRgb}
    of jlCmyk:
      {jcCmyk, jcYcck}
  if opts.colour in allowed:
    result = opts.colour
  elif opts.colour == jcDefault:
    result =
      case opts.layout
      of jlGrey: jcGrey
      of jlRgb, jlRgba, jlBgr, jlBgra: jcYCbCr
      of jlCmyk: jcCmyk

func hasChroma*(colour: JpegColour): bool {.inline.} =
  ## Whether the stored model uses Cb and Cr and their own table slot.
  colour in {jcYCbCr, jcYcck}

func planMetadata*(
    opts: JpegEncodeOptions, colour: JpegColour, jfif: var JfifDensity
): JpegStatus =
  ## Checks the metadata options for the resolved stored model.
  let density = opts.density
  if opts.sharedTables and opts.segments.len != 0:
    result = jsBadMetadata
  elif (opts.sharedTables or colour notin {jcGrey, jcYCbCr}) and
      density != DefaultDensity:
    result = jsBadMetadata
  elif density.unit == juUnknown:
    result = jsBadMetadata
  else:
    let
      x = round(density.x)
      y = round(density.y)
    # Positive comparisons reject NaN and infinities before integer conversion.
    if not (x >= 1 and x <= 65535 and y >= 1 and y <= 65535):
      result = jsBadMetadata
    else:
      result = validateSegments(opts.segments)
      jfif = (uint16(x), uint16(y), density.unit)

func frameComponents*(
    colour: range[jcGrey .. jcYcck], subsampling: JpegSubsampling
): FrameComponents =
  ## Gives the component IDs, sampling factors and table slots for a stored model.
  let ids =
    case colour
    of jcGrey:
      [1'u8, 0, 0, 0]
    of jcYCbCr:
      [1'u8, 2, 3, 0]
    of jcRgb:
      [byte('R'), byte('G'), byte('B'), 0]
    of jcCmyk:
      [byte('C'), byte('M'), byte('Y'), byte('K')]
    of jcYcck:
      [1'u8, 2, 3, 4]
  let count =
    case colour
    of jcGrey: 1
    of jcYCbCr, jcRgb: 3
    of jcCmyk, jcYcck: 4
  result = FrameComponents(count: count)
  for i in 0 ..< result.count:
    result.entries[i] = FrameComponent(id: ids[i])
  if colour.hasChroma:
    result.entries[1].table = 1
    result.entries[2].table = 1
    let (h, v) =
      case subsampling
      of jss420:
        (2'u8, 2'u8)
      of jss422:
        (2'u8, 1'u8)
      of jss444:
        (1'u8, 1'u8)
    result.entries[0].hSamp = h
    result.entries[0].vSamp = v
    if colour == jcYcck:
      result.entries[3].hSamp = h
      result.entries[3].vSamp = v

proc addWord(dst: var seq[byte], value: uint16) {.inline.} =
  dst.add [byte(value shr 8), byte(value and 0xff)]

proc startSegment(dst: var seq[byte], marker: byte, payloadSize: uint16) {.inline.} =
  dst.add [0xff'u8, marker]
  dst.addWord(payloadSize + 2)

proc writeSoi*(dst: var seq[byte]) =
  ## Appends the start-of-image marker.
  dst.add [0xff'u8, 0xd8]

proc writeApp0*(dst: var seq[byte], density: JfifDensity = (1'u16, 1'u16, juNone)) =
  ## Appends JFIF 1.01 with a validated density and no thumbnail.
  dst.startSegment(0xe0, 14)
  dst.add [0x4a'u8, 0x46, 0x49, 0x46, 0, 1, 1, byte(density.unit)]
  dst.addWord(density.x)
  dst.addWord(density.y)
  dst.add [0'u8, 0]

proc writeApp14*(dst: var seq[byte], ycck: bool) =
  ## Appends Adobe APP14 with transform 2 for YCCK or 0 otherwise.
  let transform = if ycck: 2'u8 else: 0'u8
  dst.add [
    0xff'u8, 0xee, 0, 14, 0x41, 0x64, 0x6f, 0x62, 0x65, 0, 100, 0, 0, 0, 0, transform
  ]

proc writeDqt*(dst: var seq[byte], slot: TableSlot, steps: array[64, byte]) =
  ## Appends one 8-bit quantisation table, taking the steps in natural order.
  dst.startSegment(0xdb, 65)
  dst.add byte(slot)
  for i in Zigzag:
    dst.add steps[i]

proc writeFrame(
    dst: var seq[byte], marker: byte, width, height: uint16, frame: FrameComponents
) =
  dst.startSegment(marker, uint16(6 + 3 * frame.count))
  dst.add 8
  dst.addWord(height)
  dst.addWord(width)
  dst.add byte(frame.count)
  for i in 0 ..< frame.count:
    let c = frame.entries[i]
    dst.add [c.id, byte(c.hSamp shl 4 or c.vSamp), byte(c.table)]

proc writeSof0*(dst: var seq[byte], width, height: uint16, frame: FrameComponents) =
  ## Appends an 8-bit baseline frame header for validated positive dimensions.
  dst.writeFrame(0xc0, width, height, frame)

proc writeSof2*(dst: var seq[byte], width, height: uint16, frame: FrameComponents) =
  ## Appends an 8-bit progressive frame header for validated positive dimensions.
  dst.writeFrame(0xc2, width, height, frame)

proc writeDht*(dst: var seq[byte], kind: HuffClass, slot: TableSlot, spec: HuffSpec) =
  ## Appends one validated Huffman specification, in length then code order.
  var symbols = 0
  for count in spec.counts:
    symbols += int(count)
  dst.startSegment(0xc4, uint16(17 + symbols))
  dst.add (byte(ord(kind)) shl 4 or byte(slot))
  dst.add spec.counts
  for i in 0 ..< symbols:
    dst.add spec.values[i]

proc writeDri*(dst: var seq[byte], interval: uint16) =
  ## Appends a restart interval in MCUs (zero disables restart markers).
  dst.startSegment(0xdd, 2)
  dst.addWord(interval)

proc writeScanHeader(
    dst: var seq[byte],
    components: openArray[FrameComponent],
    ss, se, ah, al, tableMask: byte,
) =
  dst.startSegment(0xda, uint16(4 + 2 * components.len))
  dst.add byte(components.len)
  for c in components:
    dst.add [c.id, byte(c.table shl 4 or c.table) and tableMask]
  dst.add [ss, se, ah shl 4 or al]

proc writeSos*(dst: var seq[byte], frame: FrameComponents) =
  ## Appends a baseline scan header for all frame components.
  dst.writeScanHeader(frame.entries.toOpenArray(0, frame.count - 1), 0, 63, 0, 0, 0xff)

proc writeProgressiveSos*(
    dst: var seq[byte], components: openArray[FrameComponent], ss, se, ah, al: byte
) =
  ## Appends the header of a validated progressive scan with unused selectors zeroed.
  let tableMask =
    if ss != 0:
      0x0f'u8
    elif ah == 0:
      0xf0'u8
    else:
      0'u8
  dst.writeScanHeader(components, ss, se, ah, al, tableMask)

proc writeEoi*(dst: var seq[byte]) =
  ## Appends the end-of-image marker.
  dst.add [0xff'u8, 0xd9]

proc writeJpegTables*(opts: JpegEncodeOptions, dst: var seq[byte]): JpegStatus =
  ## Appends a tables-only stream with baseline quantisation tables and, for
  ## `jhStandard`, Annex K Huffman tables. Returns `jsBadQuality` for quality 0,
  ## `jsBadColour` for an incompatible stored model or `jsBadMetadata` for disallowed
  ## metadata options. Valid metadata is used only in image streams. On failure `dst`
  ## is unchanged.
  let colour = storedColour(opts)
  if opts.qualityStatus != jsOk:
    result = jsBadQuality
  elif colour == jcDefault:
    result = jsBadColour
  else:
    var density: JfifDensity
    result = planMetadata(opts, colour, density)
    if result == jsOk:
      dst.writeSoi()
      dst.writeDqt(0, scaleQuantTable(AnnexKLumaQuant, opts.quality))
      if colour.hasChroma:
        dst.writeDqt(1, scaleQuantTable(AnnexKChromaQuant, opts.quality))
      if opts.huffman == jhStandard:
        dst.writeDht(hcDc, 0, AnnexKLumaDc)
        dst.writeDht(hcAc, 0, AnnexKLumaAc)
        if colour.hasChroma:
          dst.writeDht(hcDc, 1, AnnexKChromaDc)
          dst.writeDht(hcAc, 1, AnnexKChromaAc)
      dst.writeEoi()
