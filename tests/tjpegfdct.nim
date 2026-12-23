## Changing F0298's input from 298631336 to 298831336 broke the literal check.

import std/assertions
import nimJPEGio/dctconsts

proc main*() =
  block constants:
    const expected =
      [2446'i64, 3196, 4433, 6270, 7373, 9633, 12299, 15137, 16069, 16819, 20995, 25172]
    doAssert [
      F0298, F0390, F0541, F0765, F0899, F1175, F1501, F1847, F1961, F2053, F2562, F3072
    ] == expected, "13-bit DCT constants"

when isMainModule:
  main()
