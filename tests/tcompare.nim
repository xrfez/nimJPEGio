## The comparison tool (tools/compare.nim) with workers that are shell scripts:
## the record a worker sends, the exit codes that count as a refusal, the last
## diagnostic line, the links followed in a folder, the probe that ends the run.
## Seen to fail (each by removing one guard, running this file and restoring it):
## the exit code rule in `outcome` (an abort after the reference record counted equal);
## the last line kept only after a nonzero exit (exit 0 showed "last"); the links left
## out of `jpegPaths` (one path, not two); the probe's exit 1 in `compareFolder` (0).
## Not on Windows: the workers are shell scripts.

import std/[assertions, os, strutils, tempfiles]
import ../src/nimJPEGio
import ../tools/compare

const
  # The record of a worker whose decode refused the file (no size, status 0).
  OursLine =
    """echo 'ours {"frame":{"marker":0,"components":0,"bits":0,"restart":0,""" &
    """"sampling":[],"expected":[]},"size":{"width":0,"height":0,"components":0},""" &
    """"status":0,"inputError":""}'"""

const ReferenceLine =
  """echo 'reference {"size":{"width":0,"height":0,"components":0},""" &
  """"diff":{"count":0,"maxDelta":0,"row":0,"column":0,"component":0}}'"""

proc worker(dir, body: string): string =
  ## A worker that ignores its arguments and runs `body` as a shell script.
  result = dir / "worker"
  writeFile(result, "#!/bin/sh\n" & body & "\n")
  setFilePermissions(result, {fpUserExec, fpUserRead, fpUserWrite})

block lastLineShownAfterNonzeroExit:
  let refused = replyText(readReply("first\nmiddle\nlast\n", 1, false), coBothRefuse, 0)
  doAssert "\"first\"" in refused and "\"last\"" in refused, refused
  let clean = replyText(readReply("first\nmiddle\nlast\n", 0, false), coEqual, 0)
  doAssert "\"last\"" notin clean, clean

block exitCodeOneRefuses:
  let dir = createTempDir("tcompare-exit", "")
  defer:
    removeDir(dir)
  let summary = compareAll(worker(dir, OursLine & "\nexit 1"), @["a.jpg"], 1)
  doAssert summary.byScale[jscFull][coBothRefuse] == 1, "exit 1 is libjpeg's refusal"

block exitCodeOtherThanOneFails:
  # Also after a reference record: a worker that aborts after sending it is not equal.
  let dir = createTempDir("tcompare-exit", "")
  defer:
    removeDir(dir)
  let summary = compareAll(worker(dir, OursLine & "\nexit 134"), @["a.jpg"], 1)
  doAssert summary.byScale[jscFull][coFailed] == 1,
    "exit 134 (an abort) must be comparison failed"
  let sent = compareAll(
    worker(dir, OursLine & "\n" & ReferenceLine & "\nexit 134"), @["a.jpg"], 1
  )
  doAssert sent.byScale[jscFull][coFailed] == 1,
    "exit 134 after the reference record must be comparison failed"

block symlinkedFilesCounted:
  let dir = createTempDir("tcompare-links", "")
  defer:
    removeDir(dir)
  writeFile(dir / "a.jpg", "not a picture")
  createSymlink(dir / "a.jpg", dir / "b.jpg")
  writeFile(dir / "c.txt", "not a picture")
  doAssert jpegPaths(dir).len == 2, "paths: " & $jpegPaths(dir)

block probeFailureEndsWithOne:
  let dir = createTempDir("tcompare-probe", "")
  defer:
    removeDir(dir)
  doAssert compareFolder(worker(dir, "exit 2"), dir, 1) == 1,
    "a failing probe ends the run with 1"
