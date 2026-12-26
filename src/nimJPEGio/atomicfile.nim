## Publishes a completed file by renaming a temporary sibling. Writes directly
## to devices, pipes and paths that name open descriptors.

import std/[options, os, strutils, tempfiles]
when defined(windows):
  import std/[widestrs, winlean]
else:
  import std/posix

{.push raises: [OSError].}

func sibling(path, name: string): string =
  # Keep the directory spelling, including any ".." reached through a link.
  result = path[0 ..< path.len - path.splitPath.tail.len] & name

proc freshSibling(path: string): string =
  result = sibling(path, genTempPath(".jpeg-", ".tmp", ".").extractFilename)

when not defined(windows):
  func decimalName(name: string): bool =
    name.len > 0 and name.allCharsInSet(Digits)

  proc descriptorEntry(path: string): bool =
    let
      (dir, name) = path.splitPath
      numbered = decimalName(name)
    if numbered or name in ["stdin", "stdout", "stderr"]:
      # Resolving the entry itself on Linux loses the descriptor in procfs.
      let parent =
        try:
          expandFilename(if dir.len == 0: "." else: dir)
        except OSError:
          "" # The open or stat on the original path reports file errors.
      if numbered:
        result = parent == "/dev/fd"
        when defined(linux):
          let parts = parent.split('/')
          case parts.len
          of 4:
            result = parts[1] == "proc" and decimalName(parts[2]) and parts[3] == "fd"
          of 6:
            # /proc/thread-self resolves through the calling thread's task directory.
            result =
              parts[1] == "proc" and decimalName(parts[2]) and parts[3] == "task" and
              decimalName(parts[4]) and parts[5] == "fd"
          else:
            discard
      else:
        result = parent == "/dev"

proc destination(
    path: string, detectDescriptor: static bool
): tuple[path: string, isDescriptor: bool] =
  result.path = path
  var links = 0
  while true:
    when detectDescriptor:
      if descriptorEntry(result.path):
        result.isDescriptor = true
        break
    if not symlinkExists(result.path):
      break
    if links == 40:
      raise newException(OSError, "too many symbolic links")
    let target = expandSymlink(result.path)
    result.path =
      if target.isAbsolute:
        target
      else:
        sibling(result.path, target)
    inc links

proc destination(path: string): string =
  result = destination(path, false).path

when defined(windows):
  type FileHandle = Handle

  const
    FILE_TYPE_CHAR = 2'i32
    FILE_TYPE_PIPE = 3'i32

  proc getFileType(
    file: Handle
  ): int32 {.importc: "GetFileType", stdcall, dynlib: "kernel32", raises: [].}

  proc checkWritable(dest: string) =
    let attributes = getFileAttributesW(newWideCString(dest))
    if attributes == -1:
      let err = osLastError()
      if err != OSErrorCode(ERROR_FILE_NOT_FOUND) and
          err != OSErrorCode(ERROR_PATH_NOT_FOUND):
        raiseOSError(err, "reading destination permissions")
    elif (attributes and FILE_ATTRIBUTE_READONLY) != 0:
      raise newException(OSError, "destination is read-only")

  proc createSibling(dest: string): tuple[handle: FileHandle, path: string] =
    while true:
      result.path = freshSibling(dest)
      result.handle = createFileW(
        newWideCString(result.path),
        GENERIC_WRITE,
        0'i32,
        nil,
        CREATE_NEW,
        FILE_ATTRIBUTE_NORMAL,
        Handle(0),
      )
      if result.handle != INVALID_HANDLE_VALUE:
        break
      let err = osLastError()
      if err != OSErrorCode(ERROR_FILE_EXISTS):
        raiseOSError(err, result.path)

  proc writeChunk(handle: FileHandle, data: pointer, size: int): int =
    var written: int32
    if writeFile(handle, data, int32(size), addr written, nil) == 0:
      raiseOSError(osLastError())
    result = int(written)

  proc closeChecked(handle: FileHandle) =
    if closeHandle(handle) == 0:
      raiseOSError(osLastError(), "closing the file")

  proc openSpecial(path: string): Option[FileHandle] =
    # The kind is asked of the handle that is then written to: a pipe counts every
    # opening as a client. Only an absent file is left to `writeAtomically`: a rename
    # would also replace one whose access list denies writing.
    let handle = createFileW(
      newWideCString(path),
      GENERIC_WRITE,
      FILE_SHARE_READ or FILE_SHARE_WRITE,
      nil,
      OPEN_EXISTING,
      FILE_ATTRIBUTE_NORMAL,
      Handle(0),
    )
    result = none(FileHandle)
    if handle == INVALID_HANDLE_VALUE:
      let err = osLastError()
      if err != OSErrorCode(ERROR_FILE_NOT_FOUND) and
          err != OSErrorCode(ERROR_PATH_NOT_FOUND):
        raiseOSError(err, "opening the file")
    elif getFileType(handle) in [FILE_TYPE_CHAR, FILE_TYPE_PIPE]:
      result = some(handle)
    else:
      closeChecked(handle)

  proc publish(temp, dest: string) =
    if moveFileExW(
      newWideCString(temp), newWideCString(dest), MOVEFILE_REPLACE_EXISTING
    ) == 0:
      raiseOSError(osLastError(), "renaming the temporary file")

else:
  type FileHandle = cint

  proc renameFile(src, dst: cstring): cint {.importc: "rename", header: "<stdio.h>".}

  proc existingMode(dest: string): Option[Mode] =
    # The kind of file and its permissions.
    var info: Stat
    if stat(dest.cstring, info) == 0:
      result = some(info.st_mode)
    else:
      let err = osLastError()
      if err != OSErrorCode(ENOENT):
        raiseOSError(err, "reading destination permissions")
      result = none(Mode)

  proc createSibling(
      dest: string, replacing: bool
  ): tuple[handle: FileHandle, path: string] =
    # A replaced file may be private, so its copy is too until it has the same mode.
    # The system cuts the mode of a new file by the umask, as for any other file.
    let mode = Mode(if replacing: 0o600 else: 0o666)
    while true:
      result.path = freshSibling(dest)
      result.handle = posix.open(
        result.path.cstring, O_WRONLY or O_CREAT or O_EXCL or O_CLOEXEC, mode
      )
      if result.handle >= 0:
        break
      let err = osLastError()
      if err != OSErrorCode(EEXIST):
        raiseOSError(err, result.path)

  proc writeChunk(handle: FileHandle, data: pointer, size: int): int =
    result = posix.write(handle, data, size)
    if result < 0:
      raiseOSError(osLastError())

  proc closeChecked(handle: FileHandle) =
    if posix.close(handle) != 0:
      raiseOSError(osLastError(), "closing the file")

  proc openForWrite(path: string, flags: cint = 0): FileHandle =
    result = posix.open(path.cstring, O_WRONLY or O_CLOEXEC or flags)
    if result < 0:
      raiseOSError(osLastError(), "opening the file")

  proc openSpecial(path: string): Option[FileHandle] =
    result = none(FileHandle)
    if destination(path, true).isDescriptor:
      # Opening the original path keeps the caller's file, even after unlink.
      result = some(openForWrite(path, O_TRUNC))
    else:
      # A rename only needs permission to write to the folder. Probe an ordinary
      # file without truncation to preserve the refusal of a read-only file.
      let mode = existingMode(path)
      if mode.isSome:
        let handle = openForWrite(path)
        if S_ISREG(mode.get):
          closeChecked(handle)
        else:
          result = some(handle)

  proc setMode(handle: FileHandle, mode: Mode) =
    if fchmod(handle, mode and Mode(0o7777)) != 0:
      raiseOSError(osLastError(), "setting the temporary file permissions")

  proc publish(temp, dest: string) =
    if renameFile(temp.cstring, dest.cstring) != 0:
      raiseOSError(osLastError(), "renaming the temporary file")

proc writeAll(handle: FileHandle, data: openArray[byte]) =
  var offset = 0
  while offset < data.len:
    let size = min(1 shl 20, data.len - offset)
    if writeChunk(handle, addr data[offset], size) != size:
      raise newException(OSError, "short write to the temporary file")
    offset += size

proc writeThrough(handle: FileHandle, data: openArray[byte]) =
  # Direct writes can accept a part of the bytes at a time.
  var offset = 0
  while offset < data.len:
    let count = writeChunk(handle, addr data[offset], min(1 shl 20, data.len - offset))
    if count == 0:
      raise newException(OSError, "the file takes no more bytes")
    offset += count

proc checkPath(path: string) {.raises: [IOError].} =
  if '\0' in path:
    raise newException(IOError, "invalid JPEG destination path " & path)

proc toIoError(e: ref OSError, action, path: string): ref IOError {.raises: [].} =
  # The first line is the system's reason; the rest can name the temporary file.
  let reason = e.msg.splitLines()[0]
  result = newException(
    IOError, "cannot " & action & " JPEG file " & path & " (" & reason & ")"
  )

proc writeAtomically*(path: string, data: openArray[byte]) {.raises: [IOError].} =
  ## Writes a sibling and publishes it once its bytes and permissions are set.
  ## Replaces whatever `path` leads to, a pipe or a device too.
  checkPath(path)
  try:
    let dest = destination(path)
    when defined(windows):
      checkWritable(dest)
      let temp = createSibling(dest)
    else:
      let kept = existingMode(dest)
      let temp = createSibling(dest, kept.isSome)
    var published = false
    try:
      try:
        writeAll(temp.handle, data)
        when not defined(windows):
          if kept.isSome:
            # Set after the writing, which would clear special mode bits.
            setMode(temp.handle, kept.get)
      finally:
        closeChecked(temp.handle)
      publish(temp.path, dest)
      published = true
    finally:
      if not published:
        removeFile(temp.path)
  except OSError as e:
    raise toIoError(e, "replace", path)

proc writeOrReplace*(path: string, data: openArray[byte]) {.raises: [IOError].} =
  ## Writes into an existing device, pipe or open descriptor. Creates or
  ## replaces other files with `writeAtomically` if the program may write to them.
  checkPath(path)
  var special = none(FileHandle)
  try:
    special = openSpecial(path)
    if special.isSome:
      try:
        writeThrough(special.get, data)
      finally:
        closeChecked(special.get)
  except OSError as e:
    raise toIoError(e, "write", path)
  if special.isNone:
    writeAtomically(path, data)
