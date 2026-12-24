## Disabled module classification, allowed imports across layers and from other
## packages, and accepted an unfinished import group. Accepted an include line
## and a from split before its module name.

import std/[assertions, os, strutils]

const
  Shared = ["types", "tables", "dctconsts"]
  Readers = [
    "bitreader", "blocks", "colour", "idct", "layout", "markers", "output",
    "progressive", "reducedidct", "sequential", "upsampling",
  ]
  Writers = [
    "bitwriter", "downsampling", "fdct", "huffcode", "input", "quant", "scanwriter",
    "segments",
  ]

iterator importClauses(source: string): string =
  var
    clause = ""
    brackets = 0
  for line in source.splitLines:
    for statement in line.split('#', 1)[0].split(';'):
      let part = statement.splitWhitespace.join(" ")
      if part.len > 0:
        if clause.len > 0:
          clause.add ' '
          clause.add part
        elif part == "import" or part.startsWith("import ") or part.startsWith("from "):
          clause = part
        if clause.len > 0:
          brackets += part.count('[') - part.count(']')
          if brackets == 0 and clause != "import" and not part.endsWith(","):
            yield clause
            clause.setLen 0
  doAssert clause.len == 0, "unfinished import clause: " & clause

iterator modulePaths(clause: string): string =
  let
    words = clause.splitWhitespace
    modules =
      if words[0] == "from":
        words[1]
      else:
        clause[6 ..^ 1].split(" except ", 1)[0]
  var prefix = ""
  for item in modules.split(','):
    let group = item.find('[')
    var path = item
    if group >= 0:
      prefix = item[0 ..< group].strip
      path = item[group + 1 ..^ 1]
    let closing = path.find(']')
    if closing >= 0:
      path.setLen closing
    let words = path.splitWhitespace
    if words.len > 0:
      yield prefix & words[0].strip(chars = {'"'})
    if closing >= 0:
      prefix.setLen 0

proc spellingError(source: string): string =
  for line in source.splitLines:
    let code = line.split('#', 1)[0]
    for statement in code.split(';'):
      let part = statement.splitWhitespace.join(" ")
      if part == "include" or part.startsWith("include "):
        return "include is not allowed"
      elif part == "from":
        return "write the module on the line of the from"

proc layerError(name, source: string): string =
  if name notin Shared and name notin Readers and name notin Writers:
    result = "unlisted module: " & name
  else:
    result = spellingError(source)
    if result.len == 0:
      for clause in importClauses(source):
        for path in modulePaths(clause):
          let
            target = path.normalizedPath.splitFile
            standard = target.dir == "std" or target.dir.startsWith("std" & DirSep)
            local = target.dir in ["", "nimJPEGio"] or target.dir == ".." / "nimJPEGio"
          if name in Writers:
            if not (
              standard or (local and (target.name in Shared or target.name in Writers))
            ):
              return name & " imports forbidden module " & path
          elif not standard and target.name in Writers:
            return name & " imports writer module " & path

block layerRules:
  doAssertRaises(AssertionDefect):
    discard layerError("segments", "import ./[types, markers")
  doAssert layerError("extra", "") == "unlisted module: extra",
    "unlisted module accepted"
  doAssert layerError("markers", "from ./segments import writeSoi") ==
    "markers imports writer module ./segments", "reader can import writer"
  doAssert layerError("markers", "include ./segments") == "include is not allowed",
    "reader include of a writer"
  doAssert layerError("markers", "from\n  ./segments import writeSoi") ==
    "write the module on the line of the from", "from split before the module name"
  doAssert layerError("segments", "import ./[types,\n  markers as headers]") ==
    "segments imports forbidden module ./markers", "writer can import reader"
  doAssert layerError("segments", "import other/types") ==
    "segments imports forbidden module other/types", "writer can import external module"
  doAssert layerError(
    "segments",
    "import\n  std/[ assertions, os ],\n  ./[types, tables]\nfrom ./huffcode import HuffSpec",
  ) == "", "writer import allowlist"

let root = currentSourcePath().parentDir.parentDir
for file in walkFiles(root / "src" / "nimJPEGio" / "*.nim"):
  let error = layerError(file.splitFile.name, readFile(file))
  doAssert error.len == 0, error
