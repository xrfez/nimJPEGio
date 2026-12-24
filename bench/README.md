# Benchmark

Times decoding, encoding and turning. From the repository's root:

    nim r -d:release bench/bench.nim

The benchmark runs all cases by default. To select cases by substring, pass one
or more arguments or set `-d:only`:

    nim r -d:release bench/bench.nim prog-420 tiles
    nim r -d:release -d:only:encode bench/bench.nim

The decoding and encoding cases use a sawtooth gradient with a little noise at
JPEG quality 85. The turning cases use the byte values 0 through 255 on repeat.
All pictures are made in memory and are the same on every run. Progressive streams
come from the test encoder in `tests/utils/jpegwrite.nim`. The other JPEG streams
come from `encodeJpeg`.

## The cases

| Name | What one call does |
|------|--------------------|
| `decode-<seq or prog>-<444, 420 or grey>-<scale>` | decodes a 2048 x 2048 picture to RGB (grey for a grey one) at `full`, `half`, `quarter` or `eighth` size, with a reused decoder |
| `encode-<444 or 420>-<optimised or standard>` | encodes 2048 x 2048 RGB pixels with either choice of Huffman tables, with a reused encoder |
| `tiles-decode-420`, `tiles-encode-420` | decodes or encodes 64 tiles of 256 x 256 RGB pixels, one after the other, with one decoder or encoder |
| `orient-<3 or 4>ch-<0..8>` | turns 4000 x 3000 pixels with 3 or 4 channels for one orientation from 0 to 8 |

## Reading the timings

A sample is one component of one pixel of the full-size picture: a 2048 x 2048 RGB
picture has 12,582,912. A reduced decode counts the same samples, so the scales of a
picture compare by the time they take for it.

After an unmeasured warm-up, a case is timed in 7 rounds of about 0.1 s each (at
least one call a round). The line shows the median round, as nanoseconds a sample and
megasamples a second, and the spread: the slowest round less the fastest, as a
percentage of the median. A large spread means the machine was disturbed; run the case
again.

An `orient-` line is one call a round, the fastest of 7, in milliseconds, and is
never compared with libjpeg.

## Comparing with libjpeg-turbo

    nim r -d:release bench/bench.nim --libjpeg
    nim r -d:release --passC:-march=x86-64-v3 bench/bench.nim --libjpeg

Use the second command on an x86-64-v3 processor (which includes AVX2). The flag
changes the build of nimJPEGio. The installed libjpeg-turbo selects its assembly
at run time.

The comparison loads the LP64 `libjpeg.so.62` memory API at run time. Set `LIBJPEG`
to select a compatible library by path. If the library or its memory API is
unavailable, the benchmark reports that and prints the usual median timings.

Each comparison first checks that both sides produce identical decoded bytes or
encoded files for every picture in the case. A differing case prints its name and
is skipped. The two sides run serially, taking turns with the same call count in
each round and reusing their respective workspaces. The line shows the fastest
round for each side in nanoseconds per full-size sample. The ratio divides
nimJPEGio's time by libjpeg's, so a value above one means libjpeg was faster.

## Comparing two builds

Numbers from two machines cannot be compared. Neither can numbers from different Nim
or C compilers or build flags.

To compare two versions of the library, build one program from each with the same
command, on the same machine:

    nim c -d:release -o:bin/bench-old bench/bench.nim    # in a checkout of the old one
    nim c -d:release -o:bin/bench-new bench/bench.nim    # in a checkout of the new one

Use the same `bench/` directory for both (copy it into the old checkout if it differs
or is missing). Run the two programs in turn, several times, with nothing else busy. A
difference smaller than what two runs of one program show is not a result.

## Counting instructions

On x86-64 Linux with x86-64-v3 support, GCC and Valgrind (including its
Callgrind headers), run `nim count` from the repository root. Use
`nim count NAME` to select cases by substring. It builds with `-d:release`
and again with `-march=x86-64-v3`.

Each measurement counts a call made with a warmed workspace. The tile case
counts one call per tile, reusing the same workspace across all 64 tiles of
128 × 128 pixels. All other cases use 1024 × 1024 pixels at quality 85.
The sample count is for the full-size input, including when decoding to a
reduced size or RGBA. The output hash covers every decoded sample or encoded
JPEG byte. If the libjpeg-turbo memory API is available, the line includes
its instructions per sample and the ratio of nimJPEGio to libjpeg-turbo.
Set `LIBJPEG` to choose a compatible library. A dash marks an unavailable
comparison.

`bench/counts.txt` records both builds with their GCC, Nim and Valgrind versions.
With matching GCC and Nim versions, `nim count` exits with status 1 if any case
uses over 3% more instructions or produces a different output hash. A drop of
over 3% suggests accepting the new count. Other GCC or Nim versions print the
measurements and skip the comparison. Libjpeg-turbo numbers are for reference.

Run `nim count -- --accept` to replace the accepted counts for all cases. The
first `--` passes the flag through Nim's command line parser. To establish a
baseline for CI, run the same command inside the Ubuntu dev container from a
checkout of the revision to accept, then commit its `bench/counts.txt`.
