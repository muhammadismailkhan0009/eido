import std/unittest
when defined(linux): import std/posix
import ../../../../../stdlib/native/nim/eido_storage

## Returns the reference mask for a width of zero through 64 bits.
proc mask(width: int): uint64 =
  if width == 64: high(uint64) else: (1'u64 shl width)-1

## Reads bits using the independent bit-by-bit test oracle.
proc modelRead(bytes: openArray[uint8], offset,width: int): uint64 =
  for i in 0..<width:
    result = result or (uint64((bytes[(offset+i) div 8] shr ((offset+i) mod 8)) and 1) shl i)

## Writes bits using the independent bit-by-bit test oracle.
proc modelWrite(bytes: var openArray[uint8], offset,width: int, value: uint64) =
  for i in 0..<width:
    let bit = uint8(1 shl ((offset+i) mod 8))
    let index = (offset+i) div 8
    if ((value shr i) and 1) != 0: bytes[index] = bytes[index] or bit
    else: bytes[index] = bytes[index] and not bit

suite "Exact-width Storage bit primitives":
  test "all offsets and widths preserve little-endian bit order and surrounding bytes":
    var raw = eidoStorageAllocateRaw(18,1)
    defer: eidoStorageRelease(raw)
    for offset in 0..80:
      for width in 0..min(64,144-offset):
        var original: array[18,uint8]
        for i in 0..<original.len:
          original[i] = uint8((i*37+offset*11+width*3) and 255)
          eidoStorageWrite(raw,int64(i),cast[int8](original[i]))
        doAssert cast[uint64](eidoStorageReadBits(raw,int64(offset),int64(width))) ==
          modelRead(original,offset,width)
        for pattern in [0'u64, high(uint64), 0xA53C90F125E78B46'u64]:
          var expected = original
          for i in 0..<original.len:
            eidoStorageWrite(raw,int64(i),cast[int8](original[i]))
          let value = pattern and mask(width)
          modelWrite(expected,offset,width,value)
          eidoStorageWriteBits(raw,int64(offset),int64(width),cast[int64](value))
          doAssert cast[uint64](eidoStorageReadBits(raw,int64(offset),int64(width))) == value
          for i in 0..<expected.len:
            doAssert cast[uint8](eidoStorageRead(raw,int64(i))) == expected[i]

  test "exact partial-bit tails and empty operations do not touch outside the range":
    for total in 0..80:
      var raw = eidoStorageAllocateBits(int64(total))
      defer: eidoStorageRelease(raw)
      check eidoStorageCapacityBits(raw) == int64(total)
      for offset in 0..total:
        let width = min(64,total-offset)
        eidoStorageWriteBits(raw,int64(offset),int64(width),cast[int64](mask(width)))
        doAssert cast[uint64](eidoStorageReadBits(raw,int64(offset),int64(width))) == mask(width)
      check eidoStorageReadBits(raw,int64(total),0) == 0
      expect IndexDefect:
        discard eidoStorageReadBits(raw,int64(total),1)
      expect IndexDefect:
        eidoStorageWriteBits(raw,int64(total),1,1)

  test "raw strided backing preserves physical-bit semantics":
    var raw = eidoStorageAllocateRaw(5,4)
    defer: eidoStorageRelease(raw)
    eidoStorageWriteBits(raw,29,64,cast[int64](0xFEDCBA9876543210'u64))
    check cast[uint64](eidoStorageReadBits(raw,29,64)) == 0xFEDCBA9876543210'u64
    check eidoStorageReadBits(raw,0,29) == 0
    check eidoStorageReadBits(raw,93,64) == 0

  test "overlapping bit copies and fills match a bitwise reference":
    var raw = eidoStorageAllocateRaw(24,1)
    defer: eidoStorageRelease(raw)
    for source in [0,1,7,8,17,63]:
      for dest in [0,1,7,8,17,63]:
        for width in [0,1,7,8,63,64,65,113]:
          var expected: array[24,uint8]
          for i in 0..<expected.len:
            expected[i] = uint8((i*47+11) and 255)
            eidoStorageWrite(raw,int64(i),cast[int8](expected[i]))
          let original = expected
          for i in 0..<width:
            modelWrite(expected,dest+i,1,modelRead(original,source+i,1))
          eidoStorageCopyBits(raw,int64(source),raw,int64(dest),int64(width))
          for i in 0..<expected.len:
            doAssert cast[uint8](eidoStorageRead(raw,int64(i))) == expected[i]
          eidoStorageFillBits(raw,int64(dest),int64(width),true)
          for i in 0..<width: modelWrite(expected,dest+i,1,1)
          for i in 0..<expected.len:
            doAssert cast[uint8](eidoStorageRead(raw,int64(i))) == expected[i]

  test "packed signed slots preserve independent neighbors and sign extension":
    var raw = eidoStorageAllocateBits(101)
    defer: eidoStorageRelease(raw)
    let view = eidoStorageViewBits[int16](raw,3,7,11,13)
    for i in 0..<7: eidoStorageWrite(view,int64(i),int16(i*103-400))
    for i in 0..<7:
      check eidoStorageRead(view,int64(i)) == int16(i*103-400)
      check eidoStorageReadBits(raw,int64(3+i*13+11),2) == 0

  test "invalid width, value, range and released capability still reject":
    var raw = eidoStorageAllocateRaw(16,1)
    expect ValueError: discard eidoStorageReadBits(raw,0,65)
    expect ValueError: eidoStorageWriteBits(raw,0,65,0)
    expect ValueError: eidoStorageWriteBits(raw,1,7,128)
    expect ValueError: eidoStorageWriteBits(raw,1,0,1)
    expect IndexDefect: discard eidoStorageReadBits(raw,-1,1)
    expect IndexDefect: eidoStorageWriteBits(raw,120,9,0)
    eidoStorageRelease(raw)
    expect AssertionDefect: discard eidoStorageReadBits(raw,0,0)

  when defined(linux):
    test "exact boundary reads and writes never cross inaccessible guard pages":
      let page = int(sysconf(SC_PAGESIZE))
      let region = mmap(nil,page*3,PROT_READ or PROT_WRITE,
        MAP_PRIVATE or MAP_ANONYMOUS,-1,0)
      doAssert region != MAP_FAILED
      defer: discard munmap(region,page*3)
      doAssert mprotect(region,page,PROT_NONE) == 0
      doAssert mprotect(cast[pointer](cast[uint](region)+uint(page*2)),page,PROT_NONE) == 0
      let start = cast[uint](region)+uint(page)
      for bytes in 1..9:
        for location in [start,start+uint(page-bytes)]:
          let raw = eidoStorageBorrowAddress(int64(location),int64(bytes),1)
          for offset in 0..<8:
            let width = min(64,bytes*8-offset)
            let value = 0xA53C90F125E78B46'u64 and mask(width)
            eidoStorageWriteBits(raw,int64(offset),int64(width),cast[int64](value))
            doAssert cast[uint64](eidoStorageReadBits(raw,int64(offset),int64(width))) == value
