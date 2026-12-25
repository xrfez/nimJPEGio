## Quantisation and Huffman tables used to encode an image.

import std/importutils
from ./tables import Zigzag, huffmanSpec
import ./[encodeoptions, huffcode, quant, scanwriter, segments, types]

{.push raises: [].}

privateAccess(JpegTables)

type
  EncodeTables* = object ## Reusable storage for the transform and entropy passes.
    steps: array[2, array[64, byte]]
    quantisers*: array[2, Quantiser] ## Narrow divisors for the transform.
    specs: array[HuffClass, array[2, HuffSpec]]
    counts*: ScanCounts ## Symbol frequencies from a progressive scan.
    codes*: ScanCodes ## Active entropy codes for writing the scan.

  CallerQuantisation* = object ## Quantisation supplied by the caller.
    steps*: array[2, WideQuantiser] ## Natural-order divisors for each table slot.
    wide*: bool ## A referenced DQT uses 16-bit precision, so use the wide transform.

  SharedHuffman* = array[HuffClass, set[TableSlot]]
    ## Slots whose definitions are still supplied by the external tables stream.

const AnnexKHuffman: array[HuffClass, array[2, HuffSpec]] =
  [[AnnexKLumaDc, AnnexKChromaDc], [AnnexKLumaAc, AnnexKChromaAc]]

func tableSlots*(colour: JpegColour): int {.inline.} =
  ## The number of table slots needed by the stored colour model.
  if colour.hasChroma: 2 else: 1

proc prepareQuantisers*(work: var EncodeTables, quality: int) =
  ## Prepares the quality-scaled Annex K steps and their transform divisors.
  work.steps[0] = scaleQuantTable(AnnexKLumaQuant, quality)
  work.steps[1] = scaleQuantTable(AnnexKChromaQuant, quality)
  for slot in 0 .. 1:
    work.quantisers[slot] = initQuantiser(work.steps[slot])

proc countBaseline(
    work: var EncodeTables,
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
) =
  let counted = countScan(components, width, height, restart, work.counts)
  assert counted

proc prepareBaseline*(
    work: var EncodeTables,
    components: openArray[ScanComponent],
    width, height, slots: int,
    restart: uint16,
    opts: JpegEncodeOptions,
): SharedHuffman =
  ## Prepares the entropy codes and returns the slots already in the tables stream.
  case opts.huffman
  of jhStandard:
    work.specs = AnnexKHuffman
    if opts.sharedTables:
      result = [{TableSlot(0), TableSlot(1)}, {TableSlot(0), TableSlot(1)}]
  of jhOptimised:
    work.countBaseline(components, width, height, restart)
    for slot in 0 ..< slots:
      for kind in HuffClass:
        work.specs[kind][slot] = optimalSpec(work.counts[kind][slot])
  for slot in 0 ..< slots:
    for kind in HuffClass:
      let valid = buildCodes(work.specs[kind][slot], work.codes[kind][slot])
      assert valid

func covers(codes: HuffCodes, counts: array[257, int64]): bool =
  for symbol in low(byte) .. high(byte):
    if counts[symbol] != 0 and codes[symbol].length == 0:
      return false
  result = true

proc loadCallerQuantisation(
    tables: JpegTables,
    slots: int,
    progressive: bool,
    quantisation: var CallerQuantisation,
): JpegStatus =
  for slot in 0 ..< slots:
    if not tables.hasQuant[slot]:
      return jsMissingTable
    let wideSlot = tables.wideQuant[slot]
    if wideSlot and not progressive:
      return jsBadTable
    quantisation.wide = quantisation.wide or wideSlot
    let limit =
      if wideSlot:
        high(uint16)
      else:
        uint16(high(byte))
    for k, i in Zigzag:
      let step = tables.quant[slot][k]
      if step notin 1'u16 .. limit:
        return jsBadTable
      quantisation.steps[slot][i] = step
  result = jsOk

proc loadCallerHuffman(
    work: var EncodeTables,
    tables: JpegTables,
    slots: int,
    progressive: bool,
    shared: var SharedHuffman,
): JpegStatus =
  var
    supplied = 0
    hasHuffman = false
    annexK = true
  for slot in 0 ..< tables.dc.len:
    for kind in HuffClass:
      let h =
        if kind == hcDc:
          tables.dc[slot]
        else:
          tables.ac[slot]
      if h.valid:
        hasHuffman = true
        if slot < slots:
          var spec: HuffSpec
          if not huffmanSpec(h, spec) or not buildCodes(spec, work.codes[kind][slot]):
            return jsBadTable
          shared[kind].incl TableSlot(slot)
          inc supplied
          annexK = annexK and spec == AnnexKHuffman[kind][slot]
  if hasHuffman and supplied != 2 * slots:
    result = jsMissingTable
  else:
    # A complete set of Annex K tables for the referenced slots selects local
    # tables for every progressive scan, as in the ordinary progressive writer.
    # The Annex K AC tables lack the progressive end-of-band run codes.
    if progressive and annexK:
      shared = default(SharedHuffman)
    result = jsOk

proc loadCallerTables*(
    work: var EncodeTables,
    tables: JpegTables,
    slots: int,
    progressive: bool,
    quantisation: var CallerQuantisation,
    shared: var SharedHuffman,
): JpegStatus =
  ## Loads the referenced quantisation slots and any complete external Huffman set.
  result = loadCallerQuantisation(tables, slots, progressive, quantisation)
  if result == jsOk:
    result = work.loadCallerHuffman(tables, slots, progressive, shared)
  if result == jsOk and not quantisation.wide:
    for slot in 0 ..< slots:
      for i, step in quantisation.steps[slot]:
        work.steps[slot][i] = byte(step)
      work.quantisers[slot] = initQuantiser(work.steps[slot])

proc prepareCallerBaseline*(
    work: var EncodeTables,
    components: openArray[ScanComponent],
    width, height, slots: int,
    restart: uint16,
    shared: var SharedHuffman,
) =
  ## Replaces missing or insufficient tables for the baseline scan.
  work.countBaseline(components, width, height, restart)
  for i in 0 ..< slots:
    let slot = TableSlot(i)
    for kind in HuffClass:
      if slot notin shared[kind] or not work.codes[kind][i].covers(work.counts[kind][i]):
        shared[kind].excl slot
        work.specs[kind][i] = optimalSpec(work.counts[kind][i])
        let valid = buildCodes(work.specs[kind][i], work.codes[kind][i])
        assert valid

proc writeQuantisation*(work: EncodeTables, slots: int, dst: var seq[byte]) =
  ## Writes the narrow quantisation tables used by a complete image.
  for slot in 0 ..< slots:
    dst.writeDqt(TableSlot(slot), work.steps[slot])

proc writeBaselineTables*(
    work: EncodeTables, slots: int, shared: SharedHuffman, dst: var seq[byte]
) =
  ## Writes local baseline definitions in slot order.
  for i in 0 ..< slots:
    let slot = TableSlot(i)
    for kind in HuffClass:
      if slot notin shared[kind]:
        dst.writeDht(kind, slot, work.specs[kind][i])

proc writeProgressiveTables*(
    work: var EncodeTables,
    kind: HuffClass,
    slots: set[TableSlot],
    resident: var SharedHuffman,
    dst: var seq[byte],
) =
  ## Writes replacements for the counted scan and installs their entropy codes.
  for slot in slots:
    let i = int(slot)
    if slot notin resident[kind] or not work.codes[kind][i].covers(work.counts[kind][i]):
      # A DHT replaces the caller's definition for all later scans too.
      resident[kind].excl slot
      let spec = optimalSpec(work.counts[kind][i])
      let valid = buildCodes(spec, work.codes[kind][i])
      assert valid
      dst.writeDht(kind, slot, spec)
