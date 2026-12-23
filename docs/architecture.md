# nimJPEGio: architecture

How the code is laid out and why. Keep it true: change it in the same commit as the code.

## Modules
- `src/nimJPEGio.nim`: the whole decoder and its public API. One decode goes through the
  marker walk and table parsing, the entropy decoding of each scan (sequential or
  progressive), the inverse DCT, then upsampling and colour conversion into the caller's
  buffer.

## Layers and import rules
The module imports only the Nim standard library. It does no file or network access: the
caller passes the bytes and the output buffer.

## Threads and data ownership
The library starts no thread and holds no global mutable state. A `JpegDecoder` owns its
workspace and reuses it between decodes: use one per thread. It keeps no reference to the
input or the output.

## Safety and speed
Input cannot be trusted. Indices and sizes are checked with ordinary `if`s, except in the
hot kernels, which run with overflow and bounds checks off and state their invariants
beside them. `-d:jpegChecked` turns the checks back on.

## Tests
- `tests/tjpegread.nim`: fixtures against libjpeg's samples, refusals, damaged streams.
  `tests/data/jpeg/make.py` writes the fixtures.
- `tests/tjpegidct.nim`: the 32-bit inverse DCT against the 64-bit one at its limit.
- `tests/tfuzzjpeg.nim`: generated and damaged streams through the probe of
  `tests/utils/jpegprobe.nim`, which the libFuzzer target `tests/fuzz/fjpeg.nim` shares.
- `tests/treadme.nim`: compiles and runs the README's example.
