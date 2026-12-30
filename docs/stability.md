# Stability

## From 1.0.0

Within 1.x, the public names exported by `import nimJPEGio`, their defaults,
and the meanings of existing fields stay the same. For example,
`JpegPicture.output` describes the layout of its pixel buffer, and decoding
leaves EXIF orientation for the caller to apply with `upright` if desired.

Where libjpeg-turbo provides a matching reference, decoding a sound JPEG with
the same options gives the same sample bytes across 1.x releases. This includes
decodes at 1/2, 1/4 and 1/8 scale with matching libjpeg-turbo settings.

A 1.x release may add enum values and option fields. Include an `else` branch
in a `case` over a library enum. Nim may say that this `else` is unreachable.
Keep it: a later 1.x release may add a value. Construct options by field name,
for example `JpegOptions(output: joStored)`, so omitted fields get their
declared defaults.

The pixels recovered from a damaged JPEG can change without notice. The status
such a file gets, for example `jsDamaged` or `jsTruncated`, may change too. A
sound JPEG keeps `jsOk`. Use `ok` or the status value to check a result.

The bytes produced by the writer, the wording of `describe`, performance, and
unexported implementation details can change without notice.

The rule for threads is in [Threads and data ownership](architecture.md#threads-and-data-ownership).

Within 1.x, a call keeps the parameters it has in 1.0.0 and the exceptions it
may raise (its `raises` list). The order and `ord` of enum values, and the text
that `$` gives for them, may also change, so do not store either. A file that
is refused in 1.0.0 may become a picture in a later release. Samples of CMYK
turned into RGB or grey may change too, because libjpeg-turbo gives no
reference for them.

## Before 1.0.0

A 0.x minor release may break existing code. The [changelog](../CHANGELOG.md)
describes breaking changes and how to update your code. The package is planned
to enter Nimble's package list with 1.0.0. Use the repository URL for 0.x releases.

To pin an exact release, add a requirement like this to your `.nimble` file.

```nim fragment
requires "https://github.com/xrfez/nimJPEGio == 0.4.0"
```

## Tested builds

The package requires Nim 2.4.2 or newer and uses only the Nim standard library.
The [CI configuration](../.github/workflows/ci.yml)
runs these builds.

| Nim version | Memory manager | Backend | System | Tests |
| --- | --- | --- | --- | --- |
| 2.4.2 | ORC | C | Linux x86-64 | Suite in release mode |
| 2.4.4 | ORC | C | Linux x86-64 | Suite in debug, release, danger, and `jpegChecked` builds, and with AddressSanitizer |
| 2.4.4 | ARC | C | Linux x86-64 | Suite in release mode |
| 2.4.4 | ORC | C++ | Linux x86-64 | Suite in release mode |
| 2.4.4 | ORC | C | Linux x86-64 (dev container) | Suite |
| 2.4.4 | ORC | C | macOS ARM64 | Suite |
| 2.4.4 | ORC | C | Windows x86-64 | Suite |

Other memory managers are not tested. With `--mm:refc`, keep one `JpegDecoder` or
`JpegEncoder` in a loop, since one-shot calls can hold much memory until a collection, and
copy a buffer with `var`, not `let`, before a call changes it.
