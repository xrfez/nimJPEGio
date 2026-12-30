## Checks module classification, layer boundaries and `nimJPEGio` in import
## statements, and `include` anywhere before the first `#` on a line.
## Template arguments, macro expansions, string escapes, block comments before
## a module on the same line, and external package origins are invisible to this scan.
## Self-checks fail when module classification, include detection, import starts,
## import continuation or termination, or forbidden import words are disabled.
## Removing `decoder` from Readers reports it as unlisted. Moving `files` back
## to Shared forbids its decoder import. Adding `import ./encoder` to the
## decoder reports a forbidden module. Removing `progwriter` from Writers
## reports it as unlisted.
## Removing `writefile` from Writers reports it as unlisted.
## Removing `within` from Writers reports it as unlisted.
## Removing `decoderstate` or `scanheader` from Readers or `encodeoptions` from Writers
## reports the omitted module as unlisted.
## Removing `enctables` from Writers reports it as unlisted.
## Removing `metacopy` from Readers reports it as unlisted.
## Removing `atomicfile` from Shared reports it as unlisted. Moving it back to
## Readers forbids its import by `writefile`.
## Removing `rowreader` from Readers reports it as unlisted.

import std/[assertions, os, strutils]

const
  Shared = [
    "types", "tables", "dctconsts", "segmentwalk", "segmentbuild", "orient",
    "atomicfile",
  ]
  Readers = [
    "bitreader", "blocks", "colour", "decoder", "decoderstate", "exif", "files", "idct",
    "layout", "markers", "metacopy", "metadata", "output", "picture", "progressive",
    "reducedidct", "rowreader", "scanheader", "sequential", "upsampling",
  ]
  #!fmt: off
  Writers = [
    "bitwriter", "downsampling", "encodeoptions", "fdct", "huffcode", "input", "quant", "scanwriter",
    "segments",
    "encoder", "enctables", "progwriter", "within", "writefile",
  ]
  #!fmt: on

proc layerError(name, source: string): string =
  const Separators = AllChars - (Letters + Digits + {'_'})
  let
    reader = name in Readers
    writer = name in Writers
  result = ""
  if not (reader or writer or name in Shared):
    result = "unlisted module: " & name
  else:
    var
      importIndent = -1
      brackets = 0
    for line in source.splitLines:
      let
        code = line.split('#', 1)[0]
        indent = code.indentation
        words = code.split(Separators)
      if "include" in words:
        return "include is not allowed"
      if indent <= importIndent and brackets <= 0 and not code.isEmptyOrWhitespace:
        importIndent = -1
        brackets = 0
      if "import" in words and importIndent < 0:
        importIndent = indent
      if importIndent >= 0:
        brackets += code.count('[') - code.count(']')
        for word in words:
          if word == "nimJPEGio" or (not reader and word in Readers) or
              (not writer and word in Writers):
            return name & " imports forbidden module " & word

block layerRules:
  var missed: seq[string] = @[]
  for (label, name, source) in [
    ("one-line import", "markers", "import ./quant"),
    ("from import", "markers", "from ./segments import writeSoi"),
    ("multiline import", "markers", "import ./types,\n\n# comment\n  ./quant"),
    ("alias", "segments", "import ./types as markers"),
    ("string path", "markers", "import \"./quant.nim\""),
    ("conditional import", "markers", "when x: import ./quant"),
    ("split from", "markers", "from\n  ./segments import writeSoi"),
    ("leading comma", "markers", "import ./types\n  , ./quant"),
    ("unindented bracket list", "markers", "import ./[types,\nquant]"),
    ("stand-alone include", "markers", "include ./types"),
    ("conditional include", "markers", "when x: include ./types"),
    ("shared to reader", "tables", "import ./markers"),
    ("shared to writer", "tables", "import ./quant"),
    ("writer to entry module", "segments", "import nimJPEGio"),
    ("unlisted module", "extra", ""),
  ]:
    if layerError(name, source).len == 0:
      missed.add label
  doAssert missed.len == 0, "accepted violations: " & missed.join(", ")
  doAssert layerError(
    "markers",
    "import ./bitreader, ./quant_1, ./input2 # include ./quant\nlet quant = input",
  ).len == 0, "ordinary words treated as imports"
  let decoderImport = layerError("decoder", "import ./encoder")
  doAssert decoderImport == "decoder imports forbidden module encoder",
    "decoder writer import reported as: " & decoderImport

let root = currentSourcePath().parentDir.parentDir
for file in walkFiles(root / "src" / "nimJPEGio" / "*.nim"):
  let error = layerError(file.splitFile.name, readFile(file))
  doAssert error.len == 0, error
