## Defines the reusable JPEG decoder workspace and its frame components.

import ./[layout, types]

type
  BlockState* = enum ## What a block or an MCU holds, the worse state first.
    missing ## no samples: it is filled
    leftOut ## a guess that `fillGuesses` leaves out: filled like `missing`
    guess ## samples decoded behind a fault: they are shown and do not count
    good ## samples decoded without a fault

  Comp* = object ## Frame geometry and the resident rows of one component.
    id*, h*, v*, tq*: int
    bw*, bh*: int ## source blocks in a non-interleaved scan
    gridW*, gridH*: int ## source blocks padded to whole MCUs
    side*: int ## samples along one side of a transformed block
    cw*, ch*: int ## visible samples
    stride*: int ## samples across a padded row
    resident*: PlaneRows ## the rows in its store; the fields above speak of the picture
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
    hasFrame, eoi, sawEoi: bool
    ri: int
    ncomp, mcusX, mcusY: int
    outW, outH: int ## picture size in output pixels
    mcuW, mcuH: int ## one whole MCU in output pixels
    comps: array[4, Comp]
    mcuRows: RowBand ## the MCU rows that every store below but `coefs` holds
    planes: array[4, seq[byte]]
    states: array[4, seq[BlockState]] ## of each component's blocks, padding included
    model: JpegColour
    peeking: bool
    inverted: bool
    rows: array[4, seq[byte]]
    xmaps: array[4, seq[int32]]
    mcuStates: seq[BlockState] ## the worst state in each MCU
    rowValid: seq[bool] ## whether no MCU of the row is missing
    coefs: array[4, seq[int16]] ## progressive: quantised coefficients, zigzag order
    coefAl: array[4, array[64, int8]]
      ## progressive: point transform reached, -1 none yet
    pquant: array[4, array[64, uint16]] ## progressive: quantisation tables as first used
    pquantSet: array[4, bool]
    scans: int ## progressive: scans accepted so far
