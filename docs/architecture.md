# nimJPEGio: architecture

How the code is laid out and why. Keep it true: change it in the same commit as the code.

## Modules
- `src/nimJPEGio.nim`: the entry module.

## Layers and import rules
(Which modules may import which; what stays free of GUI-toolkit and platform code. When this is
decided, a test should enforce it.)

## Threads and data ownership
(What runs where; what crosses threads.)
