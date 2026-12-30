# nimJPEGio: architecture

How the code is laid out and why. Keep it true: change it in the same commit as the code.

## Modules

Internal modules live under `src/nimJPEGio/`. The imports below list internal modules.

- `src/nimJPEGio.nim` holds the public module documentation and re-exports the API.
  Imports `decoder`, `decoderstate`, `encodeoptions`, `encoder`, `files`, `markers`,
  `metacopy`, `metadata`, `orient`, `picture`, `rowreader`, `segmentbuild`, `segmentwalk`,
  `types`, `within`, and `writefile`.
- `types` defines the shared tables, colour, status and metadata types, as well as
  the decode options and results. It provides the status helpers `describe` and `ok`.
  Construct decode settings with `JpegOptions()` to initialize their defaults.
- `decoderstate` defines the reader's `Comp` and `JpegDecoder` types. A bare
  `var dec: JpegDecoder` works because its options field has an initializer.
  Each decode resets the options. Imports `layout` and `types`.
- `encodeoptions` defines the writer's input layout, chroma sampling, Huffman mode
  and options. Construct write settings with `JpegEncodeOptions()` to initialize
  their defaults. Imports `types`.
- `decoder` peeks at headers, sizes the store, drives sequential and progressive decoding
  down the picture (see "From the scan to the rows"), and provides the output size and pixel
  density helpers. Imports `decoderstate`, `layout`, `markers`, `output`, `progressive`,
  `scanheader`, `segmentwalk`, `sequential`, and `types`.
- `rowreader` provides `JpegRows`, `startRows` and `nextRows`, which read a picture a few rows
  at a time. It checks the calls and leaves the rest to the driver in `decoder`. Imports
  `decoder`, `decoderstate`, `output`, and `types`.
- `layout` computes scaled plane geometry, resident buffer sizes and reduced-decode
  limits without allocating. Its `RowBand` says which rows of the picture a store holds and
  in which slot each lies (see "Rows and slots"). Imports `types`.
- `tables` holds the shared T.81 Annex K Huffman specifications, builds Huffman
  tables and reads quantisation tables. It builds the four standard decode tables
  at compile time. Imports `types`.
- `segmentwalk` finds markers and checks segment lengths for image headers and standalone tables,
  and names the format of a stream from its first bytes, or JPEG-LS from its headers.
  It classifies segments by marker and identifier for the header reader and the
  `jpegSegments` iterator, which yields byte ranges in the input. Imports `tables` and `types`.
- `segmentbuild` is shared by the reader and writer layers. Its `addSegment`, `addExif`,
  `addXmp`, `addIccProfile` and `addComment` routines append whole APPn or COM segments
  to `JpegEncodeOptions.segments` in call order and leave the destination unchanged on
  failure. Exif accepts up to 65,527
  TIFF bytes and XMP up to 65,502 packet bytes. ICC requires a nonempty profile and can
  split it into as many as 255 chunks of up to 65,519 profile bytes. `validateSegments`
  checks that the supplied bytes are consecutive complete APPn or COM segments and
  uses `segmentwalk` to identify and reject JFIF and Adobe. `setOrientation` updates the
  first orientation entry in the first Exif segment when that entry is readable, or
  appends a minimal Exif segment for values 2–8 when Exif is absent.
  Imports `segmentwalk` and `types`.
- `markers` interprets frame headers, metadata and standalone tables. It keeps JFIF
  density from the last complete JFIF header and EXIF facts from the first EXIF
  segment, along with ICC and XMP presence. These facts are final at the first scan.
  Imports `decoderstate`, `exif`, `layout`, `segmentwalk`, `tables` and `types`.
- `exif` reads orientation, both resolutions and the unit from TIFF IFD0 in either
  byte order and reports readable facts from damaged directories. Imports `types`.
- `metadata` joins ICC profile chunks and copies selected APPn and COM segments before
  the first scan or EOI. Imports `segmentwalk` and `types`.
- `metacopy` checks JPEG framing through the first EOI or the end of a stream with a scan.
  It measures the retained bytes, then copies them and the replacement segments into a
  temporary buffer before appending to the destination. The strip call reads orientation
  and ICC chunks from the headers first. The calls for files read with `readJpegBytes`,
  run the same edit in memory and pass the result to `atomicfile`. Imports `atomicfile`,
  `exif`, `files`, `metadata`, `segmentbuild`, `segmentwalk`, `tables` and `types`.
- `atomicfile` replaces a file by writing a sibling and renaming it over the target. Its
  `writeOrReplace` writes directly to devices, pipes and paths that name open descriptors,
  and `writefile` and the metadata edits of files go through it.
  It follows symbolic links, refuses a file that the program may not write to, keeps an
  existing target's permissions, removes the sibling on failure and turns every
  `OSError` into an `IOError` with the path.
- `orient` applies EXIF orientation to packed pixels or a `JpegPicture` on request. Imports `types`.
- `files` reads a path in growing chunks with a byte limit. `readJpeg` probes for
  EOF and passes the bytes to `picture`. `peekJpegFile` uses the decoder's header
  and format checks to decide when to stop reading. Imports `decoder`, `picture`
  and `types`.
- `picture` turns bytes into a `JpegPicture` with pixels of its own, collects its
  ICC profile, and peeks at a string. Imports `decoder`, `decoderstate`, `metadata`
  and `types`.
- `writefile` encodes pixels or a `JpegPicture` in memory with `writeJpeg` or
  `writeJpegWithin` and passes the result to `atomicfile`. Imports `atomicfile`,
  `encodeoptions`, `encoder`, `types` and `within`.
- `within` tries JPEG qualities against a byte limit. It reuses one encoder and
  swaps two output buffers to retain the last fitting result. Imports `encodeoptions`,
  `encoder` and `types`.
- `huffcode` builds canonical codes indexed by symbol and optimal specifications
  from symbol counts. It uses the Annex K specifications from `tables`.
- `bitwriter` buffers entropy bits and stores four bytes together when none needs stuffing.
  Block reservations cover buffered bytes and stuffing. Restart markers and scan ends
  flush the remaining bits with one-bits for padding.
- `scanwriter` counts or writes sequential entropy and provides scan geometry,
  MCU traversal and Huffman symbol output for both scan writers. Imports
  `bitwriter` and `huffcode`.
- `progwriter` counts or writes the entropy of first and refinement DC or AC scans
  from MCU-padded zigzag coefficient stores given the full frame geometry.
  DC scans may interleave components and refinement writes one raw bit per block.
  AC scans visit one component's visible blocks and group trailing correction bits
  with end-of-band runs. Both support point transforms and restart intervals.
  Imports `bitwriter` and `scanwriter`.
- `bitreader` reads entropy-coded bits, Huffman symbols, and restart markers. Imports `types`.
- `dctconsts` defines the 13-bit fixed-point DCT weights.
- `input` splits grey, RGB, RGBA, BGR, BGRA and CMYK pixels into padded rows. YCCK uses the
  same RGB-to-YCbCr equations as YCbCr, on the complement of the CMY samples
  after the storage polarity is applied. K keeps that polarity.
- `downsampling` averages horizontal pairs or 2x2 boxes of padded chroma samples. It has no decoder imports.
- `fdct` uses the accurate integer DCT to transform level-shifted 8x8 blocks
  into natural-order coefficients scaled by eight. Imports `dctconsts`.
- `quant` holds the Annex K quantisation tables and scales them to libjpeg
  quality. Its precomputed divisors account for DCT scaling. It quantises in
  zigzag order, rounding ties away from zero. Imports `tables`.
- `enctables` prepares the image's quantisation divisors and entropy codes,
  validates caller-supplied tables, and writes the local table definitions.
  It counts baseline symbols unless standard tables are requested. Before each
  Huffman-coded progressive scan, it keeps a caller's definition if it covers
  the counted symbols, or installs a local replacement. When every referenced
  Huffman table matches T.81 Annex K, the progressive image writes its own tables.
  Imports `encodeoptions`, `huffcode`, `quant`, `scanwriter`, `segments`,
  `tables` and `types`.
- `encoder` checks metadata, image geometry and input span, fills component rows, transforms
  visible blocks and writes baseline or progressive scans from the same coefficient
  store.
  Progressive follows libjpeg's default script for the stored colour model, using the
  same four-component script for CMYK and YCCK. It puts DRI before the first SOS after its
  DHT segments. Stored RGB and CMYK use full-size components, letter IDs
  and table slot zero throughout. YCCK uses IDs 1–4 and slots 0, 1, 1, 0. Y and K
  are full size, and subsampling applies to Cb and Cr. Complete streams use
  JFIF with rounded density for grey and YCbCr, Adobe transform 0 for RGB and CMYK,
  and Adobe transform 2 for YCCK.
  The caller's segments follow that marker before DQT. With shared tables the image
  requires default density and empty segments, omits APP markers and quantisation
  tables, and carries only picture-specific Huffman tables. Automatic CMYK and
  YCCK inversion follows the Adobe marker. It writes the picture's ICC profile
  when it fits.
  Imports `bitwriter`, `downsampling`, `encodeoptions`, `enctables`, `fdct`,
  `input`, `progwriter`, `quant`, `scanwriter`, `segmentbuild`, `segments` and `types`.
- `segments` checks metadata options for both writers and writes baseline and progressive headers
  and tables-only streams. Imports `encodeoptions`, `huffcode`, `quant`, `scanwriter`, `segmentbuild`,
  `tables`, and `types`.
- `idct` transforms dequantised blocks into samples. Imports `dctconsts`.
- `reducedidct` transforms an 8x8 block of dequantised coefficients directly into 4x4, 2x2 or 1x1 samples. Imports `idct`.
- `blocks` reads sequential and progressive coefficients from the entropy stream. Imports `bitreader`, `tables`, and `types`.
- `scanheader` reads the component and table selectors of a scan header, counts the scan's
  MCUs, and gives and marks the blocks each component has in an MCU, for interleaved and
  single-component scans. It works out once for each row of MCUs where the store holds it.
  Imports `decoderstate`, `layout` and `types`.
- `sequential` validates and decodes sequential scans. The loop over a scan's MCUs works
  on a cursor: it can stop before any MCU and go on from there with the same result. It
  also stops before a row that the store does not hold.
  `runScan` runs it to the end of the scan in one go. The module fills missing Huffman
  slots 0 and 1 from the standard tables in the current image's decoder tables.
  Later DHT definitions replace those entries. Imports `bitreader`, `blocks`,
  `decoderstate`, `idct`, `reducedidct`, `scanheader`, `tables`, and `types`.
- `progressive` validates scan scripts, assembles coefficient planes, and transforms the completed
  blocks. Imports `bitreader`, `blocks`, `decoderstate`, `idct`, `layout`, `reducedidct`,
  `scanheader`, `tables`, and `types`.
- `upsampling` scales component planes to rows at the selected output width. It refuses a
  row made of one that the plane does not hold. Imports `decoderstate` and `layout`.
- `colour` converts rows between colour models. It has no decoder imports.
- `output` works on one MCU row at a time. It finds the state of each MCU of a row (good,
  a guess, a guess left out, or missing), then upsamples, converts and packs the picture rows
  that are ready, each at its destination offset, and fills the MCUs that are missing or left
  out. Imports `colour`,
  `decoderstate`, `layout`, `types`, and `upsampling`.

Reader and writer modules can import their own layer, shared modules and the
standard library. The shared modules are `types`, `tables`, `dctconsts`,
`segmentwalk`, `segmentbuild`, `orient` and `atomicfile`. They can import each other and the
standard library.

## Reduced decoding

The frame header gives the source MCU grid for all scales. At a reduced scale,
`layout` checks the sample, source-block and progressive coefficient-store limits
for both the header peek and the decode. Scan traversal and validity use source
block coordinates. Each inverse transform writes at its component's output block
side. At reduced scales, the sample limit bounds plane size because each plane fits
within the output dimensions plus up to 15 samples of MCU padding on each axis. Components sampled at half the maximum on both axes use twice the reduced side,
so their rows copy directly. Output rows and the filled areas of missing MCUs use
the selected scale. Progressive scans retain all 64 coefficients per padded block.

## Rows and slots

Component geometry (`ch`, `bh`, `mcusY`) describes the full picture. The resident rows of
a component size its sample plane and block states, and the MCU rows held size the states
of MCUs. A store is a ring of K MCU rows: row b of the picture lies in slot b mod K, and
so do its block rows and sample rows in the bands of each component. `holds` and `slot` of
`RowBand` are the only place with this rule. When all MCU rows are held, every row lies in
the slot of its own number. The coefficients of a progressive picture are always stored for
the whole picture and have no slots.

`takeMcuRow` gives a row its slot and resets its block states. A row that is not held is
not decoded, judged, transformed or written, and an output row made of one is refused.
Smooth enlarging picks neighbours up to the edge of the picture before it looks for their
slots. The last picture row of an MCU row then needs the next MCU row, so `output` writes
it only when that row has been judged.

## From the scan to the rows

`decoder` reads the header of the first scan before it sizes the store. K is

- 1 for a sequential picture whose first scan holds every component, and 2 where a component
  is enlarged up and down with the triangle filter (at most `mcusY`);
- `mcusY` for every other picture, because a later scan returns to the first row, and for a
  call whose input and output overlap, because the ring writes rows while the scan is read.

`PictureRows` says how far a picture has come. `admitPicture` reads the headers up to the
first scan. `startPicture` checks the header of that scan, and chooses and sizes the store. It
decodes nothing, so a picture that starts has rows, whatever its scans hold. `readyMcuRow`
takes the next MCU row, decodes the scan up to its end, judges it, and says which picture rows
are ready. With all rows held it decodes every scan before the first row instead. `emitRows`
writes the rows. They have to be written before the next `readyMcuRow`, which gives the
oldest slot to the next row. After damage the scan can go on whole rows further down: the rows between are taken and
judged like the others, and stay missing. `finalStatus` gives the verdict once every row is
judged. Good MCUs are counted when their row is judged, since its flags do not outlast it.

`writeRows` goes on with a picture by any number of rows and readies MCU rows only as they
are needed. `decodeJpeg` asks it for all rows at once, `nextRows` for those that fit into the
caller's buffer. Rows are placed by their number in that batch, so `bottomUp` turns each batch
on its own. `JpegRows` keeps the decoder, the `PictureRows` and the length of the data, and
no address: every call gets the data anew.

`decodeImpl` can be told to hold all rows. The tests compare the two stores that way.

## Layers and import rules

The decoder takes in-memory input and a caller-owned output buffer. `picture` calls
it and sizes new pixels when the decoder reaches its output buffer check. In `files`,
`readJpeg` uses the bounded file reader, then `picture`. The file is closed before
decoding begins. File reads can block the calling thread.

`writeJpeg` and `writeJpegWithin` encode before opening the file. An encoding refusal
returns its status without touching the path. After a successful encode,
`writeOrReplace` in `atomicfile` opens devices and pipes directly. It also opens the
original path directly when a path or a link names an open file descriptor. An ordinary
file that the program may not write to is refused. Writable ordinary paths and new files
go to `writeAtomically`, which writes a sibling and
renames it, so a failed write leaves the old file as it was. The calls that edit
metadata write through `writeOrReplace` too, with the target rules of `writeJpeg`. File
errors raise `IOError`. File writes can block the calling thread.

## Threads and data ownership
The library starts no thread and holds no global mutable state. A `JpegDecoder` owns its
workspace and reuses it between decodes: use one per thread. It keeps no reference to the
input or the output.

Each thread uses its own `JpegEncoder`. It keeps about two bytes per stored
sample of the largest picture so far (chroma at its reduced size). After growing
for a larger picture it can hold up to twice that, and the old store too while
it grows; a fresh `JpegEncoder()` holds no spare. The coefficient store lets the
encoder finish reading the input before appending anything, even when the
pixels are part of the destination.

[`tests/tjpegthreads.nim`](../tests/tjpegthreads.nim) compares decode results, pixels,
encoded bytes and the metadata calls from eight threads with a serial run. After
the threads start, each repeats `copySegments`, `stripMetadata`, `replaceMetadata`
and `readIccProfile` on the two files that have metadata. Each thread reuses its
own decoder and encoder.

## Safety and speed
Input cannot be trusted. Indices and sizes are checked with ordinary `if`s, except in the
hot kernels, which run with overflow and bounds checks off and state their invariants
beside them. `-d:jpegChecked` turns the checks back on.

## Developer commands

From a checkout:

- `nim test` runs the test suite.
- `nim testRelease` runs it in release and danger builds.
- `nim docs` writes the HTML API documentation.
- `nim c -r tests/tester.nim --flags:-d:jpegChecked` keeps the compiler's bounds and overflow
  checks in the inner loops.
- `nim asan NAME --flags:-d:jpegChecked` adds those checks to an AddressSanitizer test run.

## Tests
- `tests/tjpegreadfixtures.nim` checks fixtures against libjpeg's samples, shared
  table streams and the default colour rule. `tests/data/jpeg/make.py` writes the fixtures.
- `tests/tjpegtwocomp.nim` checks pictures of two components against libjpeg's samples in
  `tests/data/jpeg/twocomp`, what they refuse, and turning, writing and copying them.
- `tests/tjpegreadrefusals.nim` checks refusals, size caps and markers read after the frame.
- `tests/tjpegreadhostile.nim` checks damaged and partial pictures, restart markers,
  cuts, splices and other hostile input.
- `tests/tjpegresync.nim` checks that a sequential scan goes on after damage at the
  next restart marker, interval by interval at every scale.
- `tests/tjpegbadcode.nim` checks that a sequential scan goes on behind a bad code, with
  the samples of a stream in which the fault is written as what libjpeg takes it for.
- `tests/tjpegscancursor.nim` checks that a sequential scan decoded in pieces gives what
  it gives in one go, for sound and damaged streams.
- `tests/tjpegrowslot.nim` checks that a store of a few MCU rows, filled and written band by
  band, gives the bytes and counts of the whole picture for many samplings, sound and
  damaged, and that rows it does not hold are refused.
- `tests/tjpegrowring.nim` checks that decoding with one or two MCU rows in memory gives the
  bytes and the result of a store of all rows, for every sequential fixture and many
  samplings, sound, cut and damaged. It also checks overlapping input and output, which
  pictures use the ring, what memory a decode takes, and the driver row by row.
- `tests/tjpegnextrows.nim` checks that `startRows` and `nextRows` give the rows, status and
  counts of one `decodeJpeg` call for every fixture, scale and output, in batches of many
  sizes, sound, cut and damaged. It also checks the calls that are refused, each followed by
  one that goes on, data that moves, and what the object holds in memory.
- `tests/utils/rowread.nim` reads a picture by rows and checks every call. The fuzz probe uses
  it too.
- `tests/utils/samplings.nim` makes the sequential streams of many samplings, sound and
  damaged, that the three tests above share.
- `tests/tjpegprogresync.nim` checks the same as `tjpegresync` for progressive scans, and that the scans
  behind a damaged one are used in both kinds of picture.
- `tests/tjpegreadprogressive.nim` checks progressive scans.
- `tests/utils/jpegread.nim` reads those fixtures, decodes into a guarded buffer and
  splits header segments.
- `tests/tjpegscale.nim` covers reduced decoding, damage, resource limits and decoder reuse.
- `tests/tjpegpitch.nim` checks decoding with `stride` and `bottomUp` through every call
  that takes a buffer: the rows against a packed decode, the bytes between and behind
  them, refusals and buffer sizes, on sound, damaged and cut streams.
- `tests/tjpeglayout.nim` checks scaled geometry, full-size fixture parity, and buffer budgets.
- `tests/tjpegentropy.nim` checks Annex K codes, bit packing, stuffing and restart markers,
  and round-trips sequential scans while comparing counted and emitted symbols.
- `tests/tjpegprogscan.nim` compares progressive scan bytes and optimized
  Huffman tables with fixtures and checks point transforms, run boundaries and
  transactional refusals.
- `tests/tjpeghuffopt.nim` checks Huffman tie order, length limiting, prefix codes and bit costs.
- `tests/tjpegmjpeg.nim` checks omitted standard Huffman tables, explicit tables
  from the stream or caller, and decoder reuse.
- `tests/tjpegsegments.nim` checks quantisation steps, header bytes and metadata, and
  decoding abbreviated pictures with a separate tables stream.
- `tests/tjpegwrite.nim` checks baseline round trips, refusals, strides, overlapping
  buffers and encoder reuse. Both writer overloads match the lengths and digests of
  528 libjpeg-turbo 3.2.0 files in `tests/data/enc/reference.txt` across grey, YCbCr,
  stored RGB and CMYK.
- `tests/tjpegencprog.nim` checks 240 progressive libjpeg fingerprints and baseline
  pixel parity for the same models, plus encoder reuse, abbreviated streams,
  metadata readback and the output capacity check.
- `tests/tjpegencycck.nim` checks 132 libjpeg-turbo YCCK fingerprints,
  baseline and progressive pixel parity, storage polarity, abbreviated streams,
  and the reserve for full-size Y and K.
- `tests/tlayers.nim` checks imports between reader and writer modules.
- `tests/tjpegexif.nim` checks JFIF and EXIF facts and their precedence, both TIFF
  byte orders, damaged and generated metadata, the first scan boundary and pixels
  in their stored orientation through every decode overload.
- `tests/tjpegicc.nim` checks `readIccProfile`: chunk order and count, cut and damaged
  headers, the size limit, and that a refusal leaves the destination alone.
- `tests/tjpegorient.nim` checks the EXIF mappings, buffer refusals and applying `upright` twice.
- `tests/tjpegfiles.nim` checks file errors, the byte limit, partial pictures and parity with `decodeJpeg`.
- `tests/tjpegpicture.nim` checks `decodeJpeg` into a picture against `readJpeg` and the
  buffer call, and that each form of the calls compiles.
- `tests/tjpegwritefile.nim` checks file output against `encodeJpeg`, replacement,
  untouched paths on refusal, file errors and readback with `readJpeg`. It cuts writes with
  a limit on the file size. It checks permissions, read-only files, a Windows access
  list that denies writing, links, pipes, redirected descriptors and removal of
  temporary files.
- `tests/tjpegpicwrite.nim` checks writing a `JpegPicture` against the calls for a buffer,
  by reading it again, and what is refused.
- `tests/tjpegwithin.nim` checks the byte limit and quality floor against ordinary
  encodes, plus metadata, shared tables, file targets and workspace reuse.
- `tests/tjpegrows.nim` checks the JFIF equations, channel order, edge extension,
  chroma rounding and untouched outputs on short buffers. It also checks that rows stored
  bottom-up give the file of the same rows turned by hand.
- `tests/tjpegcolour.nim` checks the kernel that turns YCbCr rows into RGB against the JFIF
  equations, for every Y, Cb and Cr in an optimised build and for a subset in a debug build.
- `tests/tjpegfdct.nim` checks the twelve weights, the forward DCT against cosine sums,
  coefficient ranges on all separable sign patterns, quantisation against exact division,
  and round trips through the inverse DCT with unit quantisation steps.
- `tests/tjpegidct.nim`: the 32-bit inverse DCT against the 64-bit one at its limit.
- `tests/tjpegreducedidct.nim` checks the reduced transforms against cosine sums, a two-pass
  integer reference and averages of full-size samples, and their 32-bit form against the
  64-bit one at its limit.
- `tests/tjpegwalk.nim` checks marker framing at every byte of handcrafted headers, metadata
  identifiers and slice offsets, and reconstruction of fixture streams.
- `tests/tjpegmetabuild.nim` checks append order, size and marker limits, metadata readback,
  and rejection of malformed segment framing.
- `tests/tjpegmetawrite.nim` checks JFIF density and metadata readback, marker order,
  unchanged pixels, refusals through the image and tables writers, and metadata
  copied from one JPEG to another through the public API.
- `tests/tjpegcopy.nim` checks `copySegments`: selection, byte preservation, framing
  and size limits.
- `tests/tjpegmetacopy.nim` checks preservation of coded bytes and decoded samples,
  removal of private segments and trailers, framing, damage and aliased inputs.
- `tests/tjpegmetafile.nim` compares the calls for files with those for bytes and checks
  same, linked, read-only and new targets, permissions, refusals, file errors and that no
  temporary file stays. On Linux it makes single system calls fail through linker wraps.
- `tests/tjpegorientset.nim` checks `setOrientation` on readable and damaged EXIF.
- `tests/tjpegparity.nim` compares 1,500 streams with `tests/data/jpeg/parity.txt`
  to catch changes in decode status, image metadata or output bytes.
- `tests/tfuzzjpeg.nim` checks that decoder internals stay private. It runs generated
  and damaged streams and every prefix of four fixtures through the probe in
  `tests/utils/jpegprobe.nim`. The probe checks segment ranges, metadata agreement
  and rows with a stride or from the bottom against a packed decode, and reads by rows.
  The libFuzzer target `tests/fuzz/fjpeg.nim` also uses the probe.
- `tests/tjpegencfuzz.nim` runs generated writer calls through the probe in
  `tests/utils/encodeprobe.nim`, which the libFuzzer target `tests/fuzz/fencode.nim` shares:
  refusals and their statuses, round trips, encoder reuse, pixels viewing the output,
  Huffman choices, shared tables and rows stored bottom-up.
- `tests/tpages.nim` checks page links, index reachability, README length, status coverage and
  the generated API reference. It compiles and runs the Markdown examples.
- `tests/ttasks.nim` checks test task arguments, exit codes, concurrent builds, and builds in
  nested and copied checkouts.
- `tests/tformat.nim` checks the same files that `nim fmt` formats, including `config.nims`
  and the Nim files in `bench/`.
- `tools/apidoc.nim` generates the [API reference](api.md) from public doc comments.

## Benchmark
`bench/bench.nim` times decoding and encoding on pictures it makes in memory, with an optional
libjpeg-turbo comparison described in `bench/README.md`.
On Linux, run `nim r -d:release tools/compare.nim FOLDER [--scales]` from the repository's
root to compare stored samples recursively with a compatible libjpeg v62 loaded at runtime.
The tool runs each decode in a child process and prints differences in path order after
all workers finish. The parity proof uses libjpeg v62 and runs on a machine with its
memory API installed; CI has no compatible library and skips this comparison.
`nim count` measures instructions per sample for warmed calls in the release and x86-64-v3
builds. It compares them with `bench/counts/gcc-<version>.txt` when that file's first
line names the running GCC and Nim; otherwise it prints the rows and does not judge.
See the [benchmark guide](../bench/README.md#counting-instructions).
