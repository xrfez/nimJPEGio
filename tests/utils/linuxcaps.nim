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
  DacReadSearch = 1'u32 shl 2 # CAP_DAC_READ_SEARCH

proc capget(
  header: var CapHeader, data: var array[2, CapSets]
): cint {.importc, cdecl, raises: [].}

proc capset(
  header: var CapHeader, data: var array[2, CapSets]
): cint {.importc, cdecl, raises: [].}

proc setCapability(capability: uint32, enabled: bool): bool =
  var
    header = CapHeader(version: CapVersion)
    data = default(array[2, CapSets])
  doAssert capget(header, data) == 0, osErrorMsg(osLastError())
  result = (data[0].effective and capability) != 0
  data[0].effective =
    if enabled:
      data[0].effective or (data[0].permitted and capability)
    else:
      data[0].effective and not capability
  doAssert capset(header, data) == 0, osErrorMsg(osLastError())

proc setOverride*(enabled: bool): bool =
  ## Returns the previous state so root can test the refusal and restore it.
  setCapability(DacOverride, enabled)

proc setReadSearch*(enabled: bool): bool =
  ## Returns the previous state of the separate override for read access.
  setCapability(DacReadSearch, enabled)
