## The comparison tool's workers, timed: a worker that runs past the time limit is
## stopped, a worker whose output fills the pipe while others run is read as it goes,
## and a worker that writes more than the output cap is stopped. The workers are
## shell scripts. Each block measures time.
## Seen to fail (each by removing one guard, running this file and restoring it):
## the time limit in `compareAll` ("took 3.0 s" for a worker stopped at 1 s); the
## reading of the pipe while the worker runs (the worker is held until its limit);
## the output cap's stop ("the cap stopped the worker after 20 s"); the readiness check
## in `readReady` (a silent worker holds the reader: "took 3.0 s").
## Runs alone: each block waits for a worker that the tool must stop or read in time.
## Not on Windows: the workers are shell scripts.

import std/[assertions, os, tempfiles, times]
import ../src/nimJPEGio
import ../tools/compare

const OursLine =
  """echo 'ours {"frame":{"marker":0,"components":0,"bits":0,"restart":0,""" &
  """"sampling":[],"expected":[]},"size":{"width":0,"height":0,"components":0},""" &
  """"status":0,"inputError":""}'"""

proc worker(dir, body: string): string =
  ## A worker that ignores its arguments and runs `body` as a shell script.
  result = dir / "worker"
  writeFile(result, "#!/bin/sh\n" & body & "\n")
  setFilePermissions(result, {fpUserExec, fpUserRead, fpUserWrite})

block workerStoppedAtLimit:
  let dir = createTempDir("tcomparetime-limit", "")
  defer:
    removeDir(dir)
  let start = epochTime()
  let summary = compareAll(worker(dir, "exec sleep 3"), @["a.jpg"], 1, limit = 1.0)
  let elapsed = epochTime() - start
  doAssert summary.byScale[jscFull][coFailed] == 1,
    "a stopped worker is comparison failed"
  doAssert elapsed < 2.5, "a worker stopped at 1 s took " & $elapsed & " s"

block pipeReadWhileRunning:
  # 192000 bytes is more than a pipe holds, so the worker waits for the reader.
  let dir = createTempDir("tcomparetime-pipe", "")
  defer:
    removeDir(dir)
  let body =
    OursLine & "\n" & """
yes 'a line of output that fills the pipe quickly' | head -n 4000
exit 1
"""
  let start = epochTime()
  let summary = compareAll(worker(dir, body), @["a.jpg"], 1, limit = 20.0)
  let elapsed = epochTime() - start
  doAssert summary.byScale[jscFull][coBothRefuse] == 1,
    "a worker that fills the pipe must be read while it runs"
  doAssert elapsed < 10.0, "the pipe held a worker for " & $elapsed & " s"

block outputCapped:
  let dir = createTempDir("tcomparetime-cap", "")
  defer:
    removeDir(dir)
  let body =
    OursLine & "\n" & """
yes 'a line of output' | head -c 3000000
exit 1
"""
  let start = epochTime()
  let summary = compareAll(worker(dir, body), @["a.jpg"], 1, limit = 20.0)
  let elapsed = epochTime() - start
  doAssert summary.byScale[jscFull][coFailed] == 1,
    "a worker writing more than the cap is comparison failed"
  doAssert elapsed < 10.0, "the cap stopped the worker after " & $elapsed & " s"
