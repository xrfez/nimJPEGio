## Seen to fail with altered JPEG bytes for each layout, an append in place of
## replacement, and swapped dimensions on readback. Opening on refusal touched
## paths for a zero width, short input and an unsupported stored colour.
## Also seen to fail, each with one line of the library changed:
## - replacing: writing in place, or not removing the temporary file ("cut write",
##   "failed rename"), ignoring the count of a write or a failed rename, a mode not
##   kept, a link not followed.
## - a read-only file: skipping the write open before replacement ("expected
##   IOError"), ignoring its error ("wrong reason"), leaving it open ("file stayed open").
## - a Windows file whose access list denies writing: ignoring that it cannot be opened
##   ("expected IOError"), and on real Windows, where Wine's skip does not apply, a file
##   that opens for writing ("a file whose access list denies writing opened").
## - a missing folder on Windows: dropping the ERROR_PATH_NOT_FOUND exception in
##   `openSpecial` (the message then says "cannot write", not "cannot replace").
## - pipes: renaming over them, for a link to one too, a second opening of a Windows
##   pipe, taking a part of the bytes or none for all, leaving the pipe open, a path
##   cut at its NUL.
## - a directory: ignoring that it cannot be opened (another reason in the message).
## - an open descriptor: sending its pathname to the ordinary file replacement or opening it
##   without truncation ("open descriptor received different bytes", "descriptor write left a file").
## - a descriptor-like name: treating an ordinary file named stdout as an open descriptor.
## No test here writes to a file in /dev: run as root, a broken library would rename over it.
## The one exception is `redirectedOutput`. It writes to /dev/stdout, /dev/stderr and
## /dev/fd/1, redirected to files in its own folder.

import std/[algorithm, assertions, os, sequtils, strutils, tempfiles]
when defined(posix):
  import std/[osproc, posix]
elif defined(windows):
  import std/[dynlib, osproc, winlean]
import nimJPEGio

const Rgb = [12'u8, 34, 56, 78, 90, 123]

when defined(linux):
  {.passL: "-Wl,--wrap=write,--wrap=rename".}

  type Fault = enum
    noFault
    partialWrite
    emptyWrite
    renameFails

  var fault: Fault ## strikes once, at the next call of its kind

  proc strikes(kind: Fault): bool {.raises: [].} =
    result = fault == kind
    if result:
      fault = noFault

  proc realWrite(
    fd: cint, data: pointer, count: int
  ): int {.importc: "__real_write", cdecl, raises: [].}

  proc wrapWrite(
      fd: cint, data: pointer, count: int
  ): int {.exportc: "__wrap_write", cdecl, raises: [].} =
    if strikes(emptyWrite):
      result = 0
    elif strikes(partialWrite):
      result = realWrite(fd, data, count - 1)
    else:
      result = realWrite(fd, data, count)

  proc realRename(
    src, dst: cstring
  ): cint {.importc: "__real_rename", cdecl, raises: [].}

  proc wrapRename(
      src, dst: cstring
  ): cint {.exportc: "__wrap_rename", cdecl, raises: [].} =
    if strikes(renameFails):
      errno = EBUSY
      result = -1
    else:
      result = realRename(src, dst)

  proc descriptorEntries(): seq[string] =
    for _, name in walkDir("/proc/self/fd", relative = true):
      result.add(name)
    result.sort()

  type
    CapHeader {.bycopy.} = object
      version: uint32
      pid: cint

    CapSets {.bycopy.} = object
      effective, permitted, inheritable: uint32

  const
    CapVersion = 0x20080522'u32 # _LINUX_CAPABILITY_VERSION_3
    DacOverride = 1'u32 shl 1 # CAP_DAC_OVERRIDE

  proc capget(
    header: var CapHeader, data: var array[2, CapSets]
  ): cint {.importc, cdecl, raises: [].}

  proc capset(
    header: var CapHeader, data: var array[2, CapSets]
  ): cint {.importc, cdecl, raises: [].}

  proc setOverride(enabled: bool): bool =
    ## Returns the previous state so root can test the refusal and restore it.
    var
      header = CapHeader(version: CapVersion)
      data = default(array[2, CapSets])
    doAssert capget(header, data) == 0, osErrorMsg(osLastError())
    result = (data[0].effective and DacOverride) != 0
    data[0].effective =
      if enabled:
        data[0].effective or (data[0].permitted and DacOverride)
      else:
        data[0].effective and not DacOverride
    doAssert capset(header, data) == 0, osErrorMsg(osLastError())

const Old = "\x00old\xFF"

type Source = enum
  fromPixels
  fromPicture

proc write(path: string, source: Source): JpegStatus =
  ## Writes the same two pixels through either call.
  case source
  of fromPixels:
    result = writeJpeg(path, Rgb, 2, 1)
  of fromPicture:
    let picture = JpegPicture(
      status: jsOk, width: 2, height: 1, output: joRgb, channels: 3, pixels: @Rgb
    )
    result = writeJpeg(path, picture)

proc encoded(): string =
  var data: seq[byte] = @[]
  doAssert encodeJpeg(Rgb, 2, 1, data) == jsOk
  result = data.mapIt(char(it)).join

proc entries(dir: string): seq[string] =
  for _, name in walkDir(dir, relative = true):
    result.add name
  result.sort()

proc failure(path: string, source: Source): string =
  ## The message of the `IOError` that the write must raise.
  result = ""
  try:
    discard write(path, source)
  except IOError as e:
    result = e.msg
  doAssert path in result, "expected IOError naming " & path & ", got " & result

when defined(posix):
  const
    LimitedWrite = "limited-write"
    Refused = 3
    FileLimit = 256
  var fileSizeLimit {.importc: "RLIMIT_FSIZE", header: "<sys/resource.h>".}: cint

  proc writeLimited(path: string, source: Source) =
    ## Ends this process with `Refused` when a write past the limit raises `IOError`.
    signal(SIGXFSZ, SIG_IGN)
    var limit: RLimit
    doAssert getrlimit(fileSizeLimit, limit) == 0
    limit.rlim_cur = FileLimit
    doAssert setrlimit(fileSizeLimit, limit) == 0
    try:
      discard write(path, source)
    except IOError:
      quit Refused

  if paramCount() == 3 and paramStr(1) == LimitedWrite:
    writeLimited(paramStr(2), parseEnum[Source](paramStr(3)))
    quit 0

when defined(windows):
  proc underWine(): bool =
    ## Wine exports its version from ntdll, which Windows does not.
    let ntdll = loadLib("ntdll.dll")
    result = ntdll != nil and ntdll.symAddr("wine_get_version") != nil

  proc icacls(args: varargs[string]) =
    ## Changes the access list of a file.
    let (output, code) = execCmdEx(quoteShellCommand(@["icacls"] & @args))
    doAssert code == 0, "icacls failed: " & output

when defined(linux):
  const DescriptorWrite = "descriptor-write"

  if paramCount() == 3 and paramStr(1) == DescriptorWrite:
    let path =
      paramStr(2).replace("/proc/PID/", "/proc/" & $getCurrentProcessId() & "/")
    doAssert write(path, parseEnum[Source](paramStr(3))) == jsOk
    quit 0

  proc checkDescriptor(dir, path: string, fd: cint, source: Source, unlinked: bool) =
    let
      outputPath = dir / "redirected.jpg"
      output = open(outputPath, fmReadWrite)
    defer:
      output.close()
      removeFile(outputPath)
    output.write(repeat(Old, 1024))
    output.flushFile()
    if unlinked:
      removeFile(outputPath)
    let before = entries(dir)
    let saved = dup(fd)
    doAssert saved >= 0
    let child =
      try:
        doAssert dup2(cint(output.getFileHandle()), fd) == fd
        startProcess(
          getAppFilename(),
          workingDir = dir,
          args = [DescriptorWrite, path, $source],
          options = {poParentStreams},
        )
      finally:
        let restored = dup2(saved, fd)
        let closed = posix.close(saved)
        doAssert restored == fd and closed == 0
    let code = child.waitForExit()
    child.close()
    doAssert code == 0, "descriptor writer exited with " & $code & " for " & path
    doAssert entries(dir) == before, "descriptor write left a file for " & path
    output.setFilePos(0)
    doAssert output.readAll() == encoded(),
      "open descriptor received different bytes for " & path

  block redirectedOutput:
    # Linux exposes the open files through procfs. Even a broken replacement
    # from this test can only rename a file in the test directory.
    let dir = createTempDir("jpegdescriptor", "")
    try:
      createSymlink("/dev/stdout", dir / "stdout.jpg")
      createSymlink("/proc/self/fd", dir / "fds")
      for source in Source:
        for (path, fd) in [
          ("/dev/stdout", STDOUT_FILENO),
          ("/dev/stderr", STDERR_FILENO),
          ("/dev/fd/1", STDOUT_FILENO),
          ("/proc/self/fd/1", STDOUT_FILENO),
          ("/proc/PID/fd/1", STDOUT_FILENO),
          ("/proc/thread-self/fd/1", STDOUT_FILENO),
          ("stdout.jpg", STDOUT_FILENO),
          ("fds/1", STDOUT_FILENO),
        ]:
          for unlinked in [false, true]:
            checkDescriptor(dir, path, cint(fd), source, unlinked)
      doAssert expandSymlink(dir / "stdout.jpg") == "/dev/stdout"
      doAssert expandSymlink(dir / "fds") == "/proc/self/fd"
    finally:
      removeDir(dir)

  block ordinaryDescriptorNames:
    let dir = createTempDir("jpegordinary", "")
    try:
      createDir(dir / "proc" / "123" / "fd")
      for path in [dir / "stdout", dir / "proc" / "123" / "fd" / "1"]:
        writeFile(path, Old)
        let previous = open(path)
        defer:
          previous.close()
        doAssert write(path, fromPixels) == jsOk
        doAssert readFile(path) == encoded()
        doAssert previous.readAll() == Old, "ordinary file was written directly"
    finally:
      removeDir(dir)

proc checkBytes(path: string, pixels: openArray[byte], opts: JpegEncodeOptions) =
  var expected: seq[byte] = @[]
  doAssert encodeJpeg(pixels, 2, 1, expected, opts) == jsOk
  doAssert writeJpeg(path, pixels, 2, 1, opts) == jsOk
  doAssert readFile(path).mapIt(byte(it)) == expected,
    "file differs from encodeJpeg for " & $opts.layout & " at quality " & $opts.quality

proc checkReplacement(path: string) =
  writeFile(path, repeat("old", 1024))
  var expected: seq[byte] = @[]
  doAssert encodeJpeg(Rgb, 2, 1, expected) == jsOk
  doAssert writeJpeg(path, Rgb, 2, 1) == jsOk
  doAssert readFile(path).mapIt(byte(it)) == expected, "old file was not replaced"

proc checkRefusal(
    dir: string,
    pixels: openArray[byte],
    width: int,
    opts: JpegEncodeOptions,
    status: JpegStatus,
) =
  let
    existing = dir / "existing.jpg"
    missing = dir / "missing.jpg"
  writeFile(existing, Old)
  doAssert writeJpeg(existing, pixels, width, 1, opts) == status
  doAssert readFile(existing) == Old, "refusal touched existing file (" & $status & ")"
  doAssert writeJpeg(missing, pixels, width, 1, opts) == status
  doAssert not fileExists(missing), "refusal created a file (" & $status & ")"

block fileOutcomes:
  let dir = createTempDir("jpegwritefile", "")
  try:
    checkBytes(dir / "grey.jpg", [12'u8, 78], JpegEncodeOptions(layout: jlGrey))
    checkBytes(dir / "rgb.jpg", Rgb, JpegEncodeOptions())
    checkBytes(
      dir / "cmyk.jpg",
      [12'u8, 34, 56, 78, 90, 123, 145, 167],
      JpegEncodeOptions(layout: jlCmyk),
    )
    checkBytes(dir / "clamped.jpg", Rgb, JpegEncodeOptions(quality: -1))
    checkReplacement(dir / "replace.jpg")

    checkRefusal(dir, Rgb, 0, JpegEncodeOptions(), jsBadSize)
    checkRefusal(dir, [12'u8], 2, JpegEncodeOptions(), jsBufferSize)
    checkRefusal(dir, Rgb, 2, JpegEncodeOptions(colour: jcYcck), jsBadColour)

    # The message's verb says where the failure came from: a missing folder is
    # the replacement's failure, not a failed open of the path.
    let absent = failure(dir / "absent" / "file.jpg", fromPixels)
    doAssert "cannot replace JPEG file" in absent, "missing folder: " & absent
    doAssertRaises IOError:
      discard writeJpeg(dir, Rgb, 2, 1)

    let path = dir / "readback.jpg"
    let pixels: array[18, byte] = default(array[18, byte])
    doAssert writeJpeg(path, pixels, 3, 2) == jsOk
    let picture = readJpeg(path)
    doAssert picture.status == jsOk, "could not read back the JPEG"
    doAssert picture.width == 3 and picture.height == 2, "wrong readback size"
  finally:
    removeDir(dir)

for source in Source:
  let dir = createTempDir("jpegreplace", "")
  try:
    let
      target = dir / "target.jpg"
      missing = dir / "missing.jpg"
      link = dir / "link.jpg"

    block directory:
      let folder = dir / "folder.jpg"
      createDir(folder)
      let error = failure(folder, source)
      when defined(posix):
        doAssert osErrorMsg(OSErrorCode(EISDIR)) in error, "wrong reason: " & error
      doAssert entries(dir) == @["folder.jpg"], "directory was changed"
      removeDir(folder)

    when defined(posix):
      block cutWrite:
        doAssert encoded().len > FileLimit, "the limit cuts nothing"
        writeFile(target, Old)
        for path in [target, missing]:
          let child =
            startProcess(getAppFilename(), args = [LimitedWrite, path, $source])
          let code = child.waitForExit()
          child.close()
          doAssert code == Refused, "cut write ended with " & $code
          doAssert readFile(target) == Old, "cut write changed the old file"
          doAssert entries(dir) == @["target.jpg"], "cut write left a file"

      block modeKept:
        for mode in [{fpUserRead, fpUserWrite, fpGroupRead}, {fpUserRead, fpUserWrite}]:
          removeFile(target)
          writeFile(target, Old)
          setFilePermissions(target, mode)
          doAssert write(target, source) == jsOk
          doAssert readFile(target) == encoded(), "file was not replaced"
          doAssert getFilePermissions(target) == mode, "mode was not kept"
        removeFile(target)

      block links:
        createSymlink("target.jpg", link)
        for existing in [false, true]:
          if existing:
            writeFile(target, Old)
          doAssert write(link, source) == jsOk
          doAssert symlinkExists(link) and expandSymlink(link) == "target.jpg",
            "link was replaced"
          doAssert not symlinkExists(target) and readFile(target) == encoded(),
            "target of the link was not replaced"
        removeFile(link)

      if not isAdmin():
        block unwritableFolder:
          writeFile(target, Old)
          setFilePermissions(dir, {fpUserRead, fpUserExec})
          try:
            for path in [target, missing]:
              discard failure(path, source)
            doAssert readFile(target) == Old, "file in an unwritable folder changed"
            doAssert entries(dir) == @["target.jpg"], "unwritable folder changed"
          finally:
            setFilePermissions(dir, {fpUserRead, fpUserWrite, fpUserExec})

      block pipe:
        removeFile(target)
        let fifo = dir / "pipe.jpg"
        doAssert mkfifo(fifo.cstring, Mode(0o600)) == 0
        createSymlink("pipe.jpg", link)
        let before = entries(dir)
        # Open before the writer, which would wait for a reader.
        let reader = posix.open(fifo.cstring, O_RDONLY or O_NONBLOCK)
        doAssert reader >= 0

        proc received(): string =
          result = newString(4096)
          let count = posix.read(reader, addr result[0], result.len)
          result.setLen(max(0, count))

        proc checkPipe() =
          var info: Stat
          doAssert lstat(fifo.cstring, info) == 0 and S_ISFIFO(info.st_mode),
            "pipe was replaced"
          doAssert symlinkExists(link), "link to a pipe was replaced"
          doAssert entries(dir) == before, "writing to a pipe left a file"

        for path in [fifo, link]:
          doAssert write(path, source) == jsOk
          checkPipe()
          doAssert received() == encoded(), "pipe got other bytes"
        discard failure(fifo & "\0suffix", source)
        doAssert received() == "", "path was cut at its NUL"
        when defined(linux):
          let descriptors = descriptorEntries()
          fault = partialWrite
          doAssert write(fifo, source) == jsOk
          doAssert fault == noFault and received() == encoded(),
            "pipe that takes a part at a time got other bytes"
          fault = emptyWrite
          discard failure(fifo, source)
          doAssert fault == noFault and received() == "", "pipe that takes nothing"
          checkPipe()
          doAssert descriptorEntries() == descriptors, "pipe stayed open"
        discard posix.close(reader)
        removeFile(link)
        removeFile(fifo)

    when defined(linux):
      block interrupted:
        writeFile(target, Old)
        let descriptors = descriptorEntries()
        for kind in [partialWrite, renameFails]:
          for path in [target, missing]:
            fault = kind
            discard failure(path, source)
            doAssert fault == noFault, $kind & " was not exercised"
            doAssert readFile(target) == Old, $kind & " changed the old file"
            doAssert entries(dir) == @["target.jpg"], $kind & " left a file"
        doAssert write(target, source) == jsOk
        doAssert descriptorEntries() == descriptors, "file stayed open"

    # Root may write to any file, and only Linux lets it give that up.
    if defined(linux) or defined(windows) or not isAdmin():
      block readOnlyFile:
        writeFile(target, Old)
        var paths = @[target]
        when defined(posix):
          createSymlink("target.jpg", link)
          paths.add link
        let
          saved = getFilePermissions(target)
          readOnly = {fpUserRead, fpGroupRead, fpOthersRead}
          before = entries(dir)
        setFilePermissions(target, readOnly)
        when defined(linux):
          let hadOverride = setOverride(false)
        try:
          for path in paths:
            let error = failure(path, source)
            when defined(posix):
              doAssert osErrorMsg(OSErrorCode(EACCES)) in error,
                "wrong reason: " & error
            doAssert readFile(target) == Old, "read-only file changed"
            doAssert entries(dir) == before, "read-only file left another"
          when defined(posix):
            doAssert getFilePermissions(target) == readOnly, "mode was changed"
        finally:
          when defined(linux):
            discard setOverride(hadOverride)
          setFilePermissions(target, saved)
        when defined(posix):
          removeFile(link)

    when defined(windows):
      block deniedFile:
        writeFile(target, Old)
        let
          user = getEnv("USERNAME")
          before = entries(dir)
        icacls(target, "/deny", user & ":(WD)")
        try:
          var file: File = nil
          if file.open(target, fmReadWriteExisting):
            file.close()
            doAssert underWine(),
              "a file whose access list denies writing opened for writing"
            echo "skipped under Wine: a file whose access list denies writing opens"
          else:
            discard failure(target, source)
            doAssert readFile(target) == Old, "file that denies writing changed"
            doAssert entries(dir) == before, "file that denies writing left another"
        finally:
          icacls(target, "/remove:d", user)

      block pipe:
        let name = r"\\.\pipe\jpegwritefile-" & $getCurrentProcessId() & $source
        # One instance: a second opening would find no server.
        let server = createNamedPipe(
          newWideCString(name), PIPE_ACCESS_INBOUND, 0, 1, 4096, 4096, 0, nil
        )
        doAssert server != INVALID_HANDLE_VALUE, "could not create a pipe"
        doAssert write(name, source) == jsOk
        var
          received = newString(4096)
          count: int32
        doAssert winlean.readFile(
          server, addr received[0], int32(received.len), addr count, nil
        ) != 0, "pipe got nothing"
        received.setLen(count)
        doAssert received == encoded(), "pipe got other bytes"
        discard closeHandle(server)
  finally:
    removeDir(dir)
