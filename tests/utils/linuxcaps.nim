## Temporarily drops Linux's file permission override for refusal tests.

import std/[assertions, os]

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

proc setOverride*(enabled: bool): bool =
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
