# nimJPEGio

A JPEG reader in plain Nim: baseline and progressive, grey, colour and CMYK, for input that cannot be trusted

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
