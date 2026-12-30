## Compares eight workers reusing their own JPEG workspaces with a serial run.
## A global coefficient block in the sequential decoder made workers disagree on pixels.
## A global byte buffer in `copySegments` and a global chunk table in `readIccProfile`
## made the metadata calls disagree.

import std/[assertions, atomics, importutils, os]
import nimJPEGio
import utils/jpegread

privateAccess(JpegRows)

type
  Fixture = object
    path: string
    scale: JpegScale
    byRows, cmyk: bool
    cut: int

  Outcome = object
    reads: seq[JpegResult]
    pixels, segments, encoded: seq[byte]
    copied, written: JpegStatus

  Meta = object
    segments, stripped, replaced, profile: seq[byte]
    copied, stripStatus, replaceStatus, profileStatus: JpegStatus

const
  Workers = 8
  Passes = 8
  RowsPerCall = 3
  # The other passes seldom meet on the two files that have metadata. This many
  # copies makes a shared buffer show, and the run stays under two seconds.
  MetaCopies = 400
  DataDir = currentSourcePath().parentDir / "data"
  CameraPath = "meta/camera.jpg"
  MotorolaPath = "meta/motorola.jpg"
  Fixtures = [
    Fixture(path: "jpeg/ycc420_64x48_q75.jpg"),
    Fixture(path: "jpeg/ycc444_33x17_rstrow.jpg", byRows: true),
    Fixture(path: "jpeg/grey_64x48_rst3.jpg", cut: 23),
    Fixture(path: "jpeg/enc_420_nonint_35x19.jpg", byRows: true),
    Fixture(path: "jpeg/enc_420_inter_35x19.jpg"),
    Fixture(path: "jpeg/ycc422_64x48_q75.jpg", scale: jscHalf),
    Fixture(path: "jpeg/ycc420_17x33_q16bit.jpg"),
    Fixture(path: "jpeg/rgb_33x17_q90.jpg", byRows: true),
    Fixture(path: "jpeg/rgb_64x48_q95.jpg"),
    Fixture(path: "jpeg/grey_64x48_opt.jpg", scale: jscEighth),
    Fixture(path: "jpeg/enc_odd_sampling_40x27.jpg"),
    Fixture(path: "jpeg/enc_h4_sampling_41x9.jpg"),
    Fixture(path: "jpeg/enc_v4_sampling_9x41.jpg", byRows: true),
    Fixture(path: "jpeg/enc_rst_fill_48x24.jpg"),
    Fixture(path: "jpeg/enc_two_scans_33x20.jpg"),
    Fixture(path: "jpeg/progressive_64x48.jpg", byRows: true),
    Fixture(path: "jpeg/progressive_420_64x48_rst2.jpg"),
    Fixture(path: "jpeg/enc_prog_rst_420_48x24.jpg", cut: 23, byRows: true),
    Fixture(path: "jpeg/enc_prog_rst_nosa_420_32x24.jpg", scale: jscQuarter),
    Fixture(path: "jpeg/enc_prog_odd_40x27.jpg"),
    Fixture(path: "jpeg/enc_prog_deep3_444_24x16.jpg"),
    Fixture(path: "jpeg/enc_prog_bands_rst_grey_96x40.jpg", byRows: true),
    Fixture(path: "jpeg/progressive_444_33x17_noise.jpg"),
    Fixture(path: "jpeg/progressive_grey_64x48_rst3.jpg", scale: jscHalf, byRows: true),
    Fixture(path: "jpeg/cmyk_17x9_q50.jpg"),
    Fixture(path: "jpeg/enc_cmyk_jfif_24x16.jpg", cmyk: true),
    Fixture(path: "jpeg/ycck_32x24_q90.jpg", byRows: true),
    Fixture(path: "jpeg/progressive_cmyk_32x24.jpg"),
    Fixture(path: CameraPath),
    Fixture(path: MotorolaPath, byRows: true),
  ]

proc fixtureIndex(path: string): int {.compileTime.} =
  result = -1
  for i, fixture in Fixtures:
    if fixture.path == path:
      result = i

const
  # The two fixtures with metadata, by name, so that a JPEG added to Fixtures moves nothing.
  MetaAt = [fixtureIndex(CameraPath), fixtureIndex(MotorolaPath)]

type Work = object
  id: int
  data: array[Fixtures.len, seq[byte]]
  serial: array[Fixtures.len, Outcome]
  meta: array[2, Meta]

var ready: Atomic[int]

proc runCase(
    rows: var JpegRows, enc: var JpegEncoder, data: openArray[byte], fixture: Fixture
): Outcome =
  let opts =
    JpegOptions(scale: fixture.scale, output: (if fixture.cmyk: joCmyk else: joRgb))
  let header =
    if fixture.byRows:
      rows.startRows(data, opts)
    else:
      peekJpeg(data, opts)
  result.reads.add header
  let
    width = outputWidth(header.info, opts.scale)
    height = outputHeight(header.info, opts.scale)
  result.pixels = newSeq[byte](outputSize(header.info, opts))
  if fixture.byRows:
    let rowBytes = width * outputChannels(header.info, opts.output)
    for row in countup(0, height - 1, RowsPerCall):
      let stop = min(row + RowsPerCall, height) * rowBytes
      result.reads.add rows.nextRows(
        data, result.pixels.toOpenArray(row * rowBytes, stop - 1)
      )
  else:
    # Use the same decoder that startRows uses, including after a partial picture.
    result.reads.add rows.dec.decodeJpeg(data, result.pixels, opts)

  var encOpts = JpegEncodeOptions(
    layout: (if fixture.cmyk: jlCmyk else: jlRgb),
    progressive: header.info.progressive,
    restartInterval: header.info.restartInterval,
  )
  result.copied = copySegments(data, encOpts.segments)
  result.written = enc.encodeJpeg(result.pixels, width, height, result.encoded, encOpts)
  result.segments = move(encOpts.segments)

proc metadataOf(data: openArray[byte], which: int): Meta =
  ## Each of the two files gets a comment of its own, of the same length: a buffer that
  ## two callers share then shows in the replaced bytes.
  let comment = [0xFF'u8, 0xFE, 0, 4, byte(65 + which), 66]
  result.copied = copySegments(data, result.segments)
  result.stripStatus = stripMetadata(data, result.stripped)
  result.replaceStatus = replaceMetadata(data, result.replaced, comment)
  result.profileStatus = readIccProfile(data, result.profile)

proc checkMeta(work: Work) =
  for n in 0 ..< MetaCopies:
    let
      which = (n + work.id) mod 2
      i = MetaAt[which]
      actual = metadataOf(work.data[i], which)
      expect = work.meta[which]
      label = Fixtures[i].path & ", worker " & $work.id & ", copy " & $n
    doAssert actual.copied == expect.copied, "copySegments status differs for " & label
    doAssert actual.segments == expect.segments,
      "copySegments bytes differ for " & label
    doAssert actual.stripStatus == expect.stripStatus,
      "stripMetadata status differs for " & label
    doAssert actual.stripped == expect.stripped,
      "stripMetadata bytes differ for " & label
    doAssert actual.replaceStatus == expect.replaceStatus,
      "replaceMetadata status differs for " & label
    doAssert actual.replaced == expect.replaced,
      "replaceMetadata bytes differ for " & label
    doAssert actual.profileStatus == expect.profileStatus,
      "readIccProfile status differs for " & label
    doAssert actual.profile == expect.profile,
      "readIccProfile bytes differ for " & label

proc runWorker(work: Work) {.thread.} =
  var
    rows: JpegRows
    enc: JpegEncoder
  # Even a worker with small fixtures waits for all the others to start.
  discard ready.fetchAdd(1)
  while ready.load() < Workers:
    sleep(1)
  checkMeta(work)
  for pass in 0 ..< Passes:
    for turn in 0 ..< Fixtures.len:
      let
        i = (turn + work.id * 3 + pass) mod Fixtures.len
        fixture = Fixtures[i]
        actual = runCase(rows, enc, work.data[i], fixture)
        label = fixture.path & ", worker " & $work.id & ", pass " & $pass
      doAssert actual.reads == work.serial[i].reads,
        "decode results differ for " & label
      doAssert actual.pixels == work.serial[i].pixels,
        "decoded pixels differ for " & label
      doAssert actual.copied == work.serial[i].copied,
        "metadata status differs for " & label
      doAssert actual.segments == work.serial[i].segments,
        "metadata bytes differ for " & label
      doAssert actual.written == work.serial[i].written,
        "encode status differs for " & label
      doAssert actual.encoded == work.serial[i].encoded,
        "encoded bytes differ for " & label

proc checkThreads() =
  var
    work: Work
    rows: JpegRows
    enc: JpegEncoder
    threads: array[Workers, Thread[Work]]
  for i, fixture in Fixtures:
    work.data[i] = readBytes(DataDir / fixture.path)
    work.data[i].setLen(work.data[i].len - fixture.cut)
    let serial = runCase(rows, enc, work.data[i], fixture)
    doAssert (serial.reads[^1].status == jsOk) == (fixture.cut == 0), fixture.path
    doAssert serial.copied == jsOk and serial.written == jsOk, fixture.path
    work.serial[i] = serial
  for which in 0 .. 1:
    let i = MetaAt[which]
    work.meta[which] = metadataOf(work.data[i], which)
    doAssert work.meta[which].copied == jsOk and work.meta[which].stripStatus == jsOk and
      work.meta[which].replaceStatus == jsOk, Fixtures[i].path
  for i in 0 ..< Workers:
    work.id = i
    createThread(threads[i], runWorker, work)
  joinThreads(threads)

checkThreads()
