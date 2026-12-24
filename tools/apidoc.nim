## Generates the Markdown API reference from the symbols exported by nimJPEGio.
## Run `nim apidoc` after editing public doc comments.
##
## Exports may name whole modules, modules with exceptions, or individual symbols.

import std/[algorithm, json, os, osproc, sequtils, strutils, tables]

const Main = "nimJPEGio"

type Exported = object
  modules: OrderedTable[string, seq[string]]
    ## path below src/ → the names it leaves out
  symbols: seq[(string, string)] ## the module's path, "" when not said, and the name

proc statements(source, keyword: string): seq[string] =
  ## Each top-level `keyword` statement of `source` on one line, without the keyword.
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#')[0]
    if line == keyword or line.startsWith(keyword & " "):
      result.add line[keyword.len .. ^1].strip
      open = true
    elif open and line.startsWith(" ") and line.strip.len > 0:
      result[^1].add " " & line.strip
    elif line.strip.len > 0:
      open = false

proc imported(source: string): Table[string, string] =
  ## Each module `source` imports, by the name it has there: `import a/[b, c as d]` gives
  ## b → a/b and d → a/c.
  for text in source.statements("import"):
    var folder = ""
    for part in text.replace("[", "[,").split(','):
      let item = part.strip
      if item.endsWith("["):
        folder = item[0 .. ^2]
        continue
      let words = item.strip(chars = {']', ' '}).split(" as ")
      if words[0].len > 0:
        let path = (folder & words[0].strip).replace(" ", "").replace("./", "")
        result[words[^1].strip.split('/')[^1]] = path
      if item.endsWith("]"):
        folder = ""

proc exported(source: string): Exported =
  let modules = source.imported
  for text in source.statements("export"):
    let halves = text.split(" except ")
    let left =
      if halves.len == 2:
        halves[1].split(',').mapIt(it.strip)
      else:
        @[]
    for name in halves[0].split(','):
      let parts = name.strip.split('.', maxsplit = 1)
      let last = parts[^1].strip(chars = {'`'})
      if parts.len == 2:
        result.symbols.add (modules.getOrDefault(parts[0].strip), last)
      elif last in modules:
        result.modules[modules[last]] = left
      else:
        result.symbols.add ("", last)

proc plain(html: string): string =
  ## The doc comment of `nim jsondoc`, back from HTML to Markdown.
  var text = html.multiReplace(
    ("<tt class=\"docutils literal\">", "`"),
    ("<tt>", "`"),
    ("</tt>", "`"),
    ("<li>", "\n- "),
    ("</p>", "\n\n"),
    ("<strong>", "**"),
    ("</strong>", "**"),
    ("<em>", "*"),
    ("</em>", "*"),
    ("<pre", "\n```\n<pre"),
    ("</pre>", "\n```\n"),
  )
  while true:
    let first = text.find('<')
    let last = text.find('>', first + 1)
    if first < 0 or last < 0:
      break
    text.delete(first .. last)
  text = text.multiReplace(
    ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")
  )
  while "\n\n\n" in text:
    text = text.replace("\n\n\n", "\n\n")
  text.strip

proc signature(entry: JsonNode): (string, string) =
  ## The declaration without the compiler's notes on effects, and what it raises, in words.
  var code = entry["code"].getStr.strip
  if entry["type"].getStr notin ["skType", "skConst", "skVar", "skLet"]:
    let pragma = code.rfind("{.")
    if pragma > 0:
      let effects = code[pragma .. ^1].splitWhitespace.join(" ")
      let at = effects.find("raises: [")
      if at >= 0:
        let what = effects[at + "raises: [".len .. ^1].split(']')[0]
        result[1] =
          if what.len == 0:
            "Raises nothing."
          else:
            "Raises: " & what & "."
      code = code[0 ..< pragma].strip
  result[0] = code

proc section(title: string, entries: seq[JsonNode]): string =
  if entries.len == 0:
    return
  result = "\n## " & title & "\n"
  for entry in entries:
    let (code, raises) = entry.signature
    result.add "\n### `" & entry["name"].getStr.strip(chars = {'`'}) &
      "`\n\n```nim fragment\n" & code & "\n```\n"
    let description = entry{"description"}.getStr.plain
    if description.len > 0:
      result.add "\n" & description & "\n"
    if raises.len > 0:
      result.add "\n" & raises & "\n"

proc apiText*(root: string): string =
  ## The text of docs/api.md for the project at `root`.
  let main = root / "src" / Main.addFileExt("nim")
  let source = readFile(main)
  let public = source.exported
  let imports = toSeq(source.imported.values)
  let scratch = getTempDir() / Main & "-apidoc-" & $getCurrentProcessId()
  defer:
    removeDir(scratch)
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(),
        "jsondoc",
        "--project",
        "--docCmd:skip",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & scratch / "cache",
        "--outdir:" & scratch / "json",
        main,
      ]
    ),
    workingDir = root,
  )
  doAssert code == 0, "nim jsondoc failed:\n" & output

  result =
    "# " & Main & ": the API\n\nEverything `import " & Main &
    "` gives you. Written by `nim apidoc` from the doc comments in `src/`.\n" &
    "For examples and other pages, see [index.md](index.md).\n"
  # A symbol exported by its name alone comes from a module the main one imports itself, when one of
  # them has it: an internal module may use the same name.
  proc has(path, name: string): bool =
    let file = scratch / "json" / path.addFileExt("json")
    fileExists(file) and
      parseFile(file){"entries"}.getElems.anyIt(
        it["name"].getStr.strip(chars = {'`'}) == name
      )

  proc single(title, name: string): bool =
    if (title, name) in public.symbols:
      return true
    ("", name) in public.symbols and
      (title in imports or not imports.anyIt(it.has(name)))

  var sections: Table[string, string]
  for path in walkDirRec(scratch / "json"):
    if not path.endsWith(".json") or path.extractFilename == "theindex.json":
      continue
    let title =
      path.relativePath(scratch / "json").changeFileExt("").replace(DirSep, '/')
    var chosen: seq[JsonNode]
    for entry in parseFile(path){"entries"}.getElems:
      let name = entry["name"].getStr.strip(chars = {'`'})
      let whole = title in public.modules and name notin public.modules[title]
      if title == Main or whole or title notin public.modules and single(title, name):
        chosen.add entry
    sections[title] = section(title, chosen)
  var titles = toSeq(sections.keys)
  titles.sort
  for title in titles:
    result.add sections[title]

when isMainModule:
  let root = currentSourcePath().parentDir.parentDir
  let path = root / "docs" / "api.md"
  let content = apiText(root)
  if not fileExists(path) or readFile(path) != content:
    createDir(path.parentDir)
    writeFile(path, content)
    echo "docs/api.md written"
