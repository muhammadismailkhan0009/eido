## Nim-backend implementation of Eido's raw Storage<Byte> substrate and
## private representation bridges used by the SDK Eido Storage<T> wrapper.
## Handles are allocation-free values; owning allocation operations alone acquire backing memory.

type
  EidoStorage*[T] = object
    data*: ptr UncheckedArray[T]
    capacity*: int64
    strideBytes*: int64
    ownsMemory*: bool
    releasable*: bool
    rawBlocks*: bool
    live*: bool
    ## A single word occupies the original descriptor's alignment padding:
    ## 21-bit packed width, 3-bit starting bit, 3-bit raw tail. Negative stride
    ## denotes a bit stride; positive stride denotes ordinary byte slots.
    bitMetadata: uint32
    ## Original allocation address when a typed raw allocation needs alignment.
    ## The public starting address may be an aligned address inside this block.
    allocationBase*: pointer

const packedWidthMask = 0x1fffff'u32

proc packedWidth[T](storage: EidoStorage[T]): int64 {.inline.} =
  int64(storage.bitMetadata and packedWidthMask)
proc packedOffset[T](storage: EidoStorage[T]): int64 {.inline.} =
  int64((storage.bitMetadata shr 21) and 7'u32)
proc bitTail[T](storage: EidoStorage[T]): uint8 {.inline.} =
  uint8((storage.bitMetadata shr 24) and 7'u32)
proc packedStride[T](storage: EidoStorage[T]): int64 {.inline.} =
  -storage.strideBytes
proc packedExtent[T](storage: EidoStorage[T]): int64 {.inline.} =
  if storage.capacity == 0: 0'i64
  else: (storage.capacity-1)*storage.packedStride+storage.packedWidth

## Requires a live storage capability before any operation touches its backing region.
proc requireEidoStorageLive[T](storage: EidoStorage[T]) {.inline.} =
  if not storage.live:
    raise newException(AssertionDefect, "Eido storage access after release")

## Requires an element index to fall inside a storage capability's slot capacity.
proc requireEidoStorageIndex[T](storage: EidoStorage[T], index: int64) {.inline.} =
  if index < 0 or index >= storage.capacity:
    raise newException(IndexDefect, "Eido storage index out of bounds")

## Validates a slot count and stride against the target address space.
proc requireEidoStorageLayout(allocations, strideBytes: int64) =
  if allocations < 0:
    raise newException(ValueError, "Eido storage allocation count cannot be negative")
  if strideBytes <= 0:
    raise newException(ValueError, "Eido storage bytes per allocation must be positive")
  if allocations > int64(high(int)) div strideBytes:
    raise newException(ValueError, "Eido storage allocation exceeds target address space")

## Eido addresses are signed Int values even on an unsigned pointer target.
## Validate before narrowing to uint; no address may wrap or truncate.
const maxStorageAddress = min(uint64(high(uint)), uint64(high(int64)))

proc requireEidoStorageAddressRange(address, count, stride: int64) =
  requireEidoStorageLayout(count, stride)
  if address < 0 or uint64(address) > maxStorageAddress:
    raise newException(ValueError, "Eido storage address exceeds target address space")
  if count > 0:
    if address == 0:
      raise newException(ValueError, "nonempty native Storage cannot use a nil address")
    let lastOffset = uint64(count * stride - 1)
    if lastOffset > maxStorageAddress - uint64(address):
      raise newException(ValueError, "Eido storage region exceeds target address space")

## Returns the byte address of one validated storage slot.
proc ordinarySlotAddress[T](storage: EidoStorage[T], index: int64): uint {.inline.} =
  requireEidoStorageLive(storage)
  requireEidoStorageIndex(storage, index)
  cast[uint](storage.data) + uint(index) * uint(storage.strideBytes)

proc eidoStorageSlotAddress[T](storage: EidoStorage[T], index: int64): uint {.inline.} =
  if storage.strideBytes < 0:
    raise newException(ValueError, "packed Storage has no byte slot address")
  ordinarySlotAddress(storage,index)

## Allocates one owning raw fixed-stride block sequence.
## This is the single physical allocation path for all owned Storage backing.
proc eidoStorageAllocateRaw*(
  allocations: int64,
  bytesPerAllocation: int64
): EidoStorage[int8] =
  requireEidoStorageLayout(allocations, bytesPerAllocation)

  result.capacity = allocations
  result.strideBytes = bytesPerAllocation
  result.ownsMemory = true
  result.releasable = true
  result.rawBlocks = true
  result.live = true
  if allocations == 0:
    return

  let byteCount = int(allocations * bytesPerAllocation)
  result.data = cast[ptr UncheckedArray[int8]](allocShared0(byteCount))
  if result.data.isNil:
    raise newException(OutOfMemDefect, "Eido raw storage allocation failed")

## Verifies a candidate address/extent is within a live raw backing region.
proc checkedStorageSubrange(
  region: EidoStorage[int8], address, count, stride: int64
): uint =
  requireEidoStorageLive(region)
  if region.strideBytes < 0:
    raise newException(ValueError, "packed Storage cannot supply byte placement")
  requireEidoStorageAddressRange(address, count, stride)
  requireEidoStorageLayout(region.capacity, region.strideBytes)
  let base = cast[uint](region.data)
  let regionBytes = uint(region.capacity * region.strideBytes)
  let start = uint(address)
  let claimBytes = uint(count * stride)
  if start < base or start - base > regionBytes or
      claimBytes > regionBytes - (start - base):
    raise newException(IndexDefect, "explicit Storage reservation outside backing region")
  start

## Creates a releasable explicit placement inside an existing region.
## Release of the result ends only this placement; it never deallocates the
## caller-owned region. Overlap tracking is an optional allocator policy.
proc eidoStorageReserveAt*(
  region: EidoStorage[int8],
  address, count, stride: int64
): EidoStorage[int8] =
  let start = checkedStorageSubrange(region, address, count, stride)
  result.data = cast[ptr UncheckedArray[int8]](start)
  result.capacity = count
  result.strideBytes = stride
  result.ownsMemory = false
  result.releasable = true
  result.rawBlocks = true
  result.live = true

## Rebase an owning raw allocation to an Eido-calculated aligned slot range.
## All alignment/padding arithmetic and original-base bookkeeping is in Eido.
## This bridge only preserves the allocator's original pointer for deallocation.
proc eidoStorageRebaseOwnedRaw*(
  storage: EidoStorage[int8],
  alignedAddress, count, stride: int64
): EidoStorage[int8] =
  requireEidoStorageLive(storage)
  if not storage.rawBlocks or not storage.ownsMemory or not storage.releasable or
      not storage.allocationBase.isNil:
    raise newException(ValueError, "rebase requires owning original raw Storage")
  if storage.capacity != 1:
    raise newException(ValueError, "rebase requires a single raw allocation block")
  if count == 0:
    raise newException(ValueError, "rebase requires nonempty Storage; allocate an empty root directly")
  let target = checkedStorageSubrange(storage, alignedAddress, count, stride)
  result = storage
  result.data = cast[ptr UncheckedArray[int8]](target)
  result.capacity = count
  result.strideBytes = stride
  if target != cast[uint](storage.data):
    result.allocationBase = storage.data

## Reinterprets one raw Storage<Byte> descriptor as typed storage without
## changing ownership, release, capacity, or stride semantics.
proc eidoStorageFromRaw*[T](storage: EidoStorage[int8]): EidoStorage[T] =
  requireEidoStorageLive(storage)
  if not storage.rawBlocks:
    raise newException(ValueError, "typed Storage requires raw Storage<Byte>")
  if storage.strideBytes < 0:
    if storage.packedWidth > int64(sizeof(T))*8:
      raise newException(ValueError, "packed Storage value does not fit physical carrier")
    result.data = cast[ptr UncheckedArray[T]](storage.data)
    result.capacity = storage.capacity
    result.ownsMemory = storage.ownsMemory
    result.releasable = storage.releasable
    result.live = storage.live
    result.allocationBase = storage.allocationBase
    result.strideBytes = storage.strideBytes
    result.bitMetadata = storage.bitMetadata
    return
  if int64(sizeof(T)) > storage.strideBytes:
    raise newException(
      ValueError,
      "Eido storage view type does not fit raw allocation block"
    )

  let targetAddress = cast[uint](storage.data)
  if not storage.data.isNil and targetAddress mod uint(alignof(T)) != 0'u:
    raise newException(ValueError, "Eido storage view is misaligned")
  if storage.capacity > 1 and
      uint(storage.strideBytes) mod uint(alignof(T)) != 0'u:
    raise newException(ValueError, "Eido storage view stride is misaligned")

  result.data = cast[ptr UncheckedArray[T]](storage.data)
  result.capacity = storage.capacity
  result.strideBytes = storage.strideBytes
  result.ownsMemory = storage.ownsMemory
  result.releasable = storage.releasable
  result.rawBlocks = false
  result.live = storage.live
  result.allocationBase = storage.allocationBase

## Exposes a typed descriptor as the equivalent raw Storage<Byte> capability.
proc eidoStorageRaw*[T](storage: EidoStorage[T]): EidoStorage[int8] =
  requireEidoStorageLive(storage)
  result.data = cast[ptr UncheckedArray[int8]](storage.data)
  result.capacity = storage.capacity
  result.strideBytes = storage.strideBytes
  result.ownsMemory = storage.ownsMemory
  result.releasable = storage.releasable
  result.rawBlocks = true
  result.live = storage.live
  result.allocationBase = storage.allocationBase
  result.bitMetadata = storage.bitMetadata

## Reports the target byte width of one typed Storage slot.
proc eidoStorageSize*[T](): int64 =
  int64(sizeof(T))

## Reports the target alignment required by one typed Storage slot.
proc eidoStorageAlignment*[T](): int64 =
  int64(alignof(T))

## Single physical native deallocation operation.
proc releaseNativeBacking(base: pointer) =
  if not base.isNil:
    deallocShared(base)

## Trusted SDK-only release of an original native allocation base.
## This never constructs an owning or readable descriptor from an address.
proc eidoStorageReleaseNativeAddress*(startingAddress: int64) =
  requireEidoStorageAddressRange(startingAddress, 1, 1)
  releaseNativeBacking(cast[pointer](uint(startingAddress)))

## Creates a non-owning raw descriptor for existing memory at an explicit address.
## Borrowed address storage may be read/written but cannot release its backing memory.
proc eidoStorageBorrowAddress*(
  startingAddress: int64,
  allocations: int64,
  bytesPerAllocation: int64
): EidoStorage[int8] =
  requireEidoStorageAddressRange(startingAddress, allocations, bytesPerAllocation)

  result.data = cast[ptr UncheckedArray[int8]](uint(startingAddress))
  result.capacity = allocations
  result.strideBytes = bytesPerAllocation
  result.ownsMemory = false
  result.releasable = false
  result.rawBlocks = true
  result.live = true

## Creates a borrowed raw descriptor at a byte offset inside the first raw block.
## The remaining bytes in that block become the new raw stride so a later typed
## reinterpretation can validate whether its element representation fits.
proc eidoStorageRawViewAt*(
  storage: EidoStorage[int8],
  byteOffset: int64
): EidoStorage[int8] =
  requireEidoStorageLive(storage)
  if not storage.rawBlocks or storage.strideBytes < 0:
    raise newException(ValueError, "Eido byte-offset view requires ordinary raw Storage<Byte>")
  if storage.capacity <= 0:
    raise newException(IndexDefect, "Eido byte-offset view requires a raw block")
  if byteOffset < 0 or byteOffset >= storage.strideBytes:
    raise newException(ValueError, "Eido byte offset is outside raw allocation block")

  result.data = cast[ptr UncheckedArray[int8]](
    cast[uint](storage.data) + uint(byteOffset)
  )
  result.capacity = 1
  result.strideBytes = storage.strideBytes - byteOffset
  result.ownsMemory = false
  result.releasable = false
  result.rawBlocks = true
  result.live = true

## Creates an allocation-free borrowed subrange of existing storage slots.
proc eidoStorageSlice*[T](
  storage: EidoStorage[T],
  start: int64,
  count: int64
): EidoStorage[T] =
  requireEidoStorageLive(storage)
  if start < 0 or count < 0 or
      start > storage.capacity or count > storage.capacity - start:
    raise newException(IndexDefect, "Eido storage slice out of bounds")

  if storage.strideBytes < 0:
    result = storage
    result.capacity = count
    result.ownsMemory = false
    result.releasable = false
    result.allocationBase = nil
    let offset = storage.packedOffset +
      (if start == storage.capacity: storage.packedExtent else: start * storage.packedStride)
    result.data = cast[ptr UncheckedArray[T]](cast[uint](storage.data) + uint(offset div 8))
    result.bitMetadata = uint32(storage.packedWidth) or (uint32(offset mod 8) shl 21)
    return

  # A zero-length slice at the end still exposes an address. Do not let
  # the one-past-end calculation wrap or produce an unrepresentable Int.
  let base = uint64(cast[uint](storage.data))
  let offset = uint64(start * storage.strideBytes)
  if base > maxStorageAddress or offset > maxStorageAddress - base:
    raise newException(ValueError, "Eido storage slice address exceeds target address space")
  let targetAddress = uint(base + offset)
  result.data = cast[ptr UncheckedArray[T]](targetAddress)
  result.capacity = count
  result.strideBytes = storage.strideBytes
  result.ownsMemory = false
  result.releasable = false
  result.rawBlocks = storage.rawBlocks
  result.live = true

## Returns the slot count represented by one live storage capability.
proc eidoStorageCapacity*[T](storage: EidoStorage[T]): int64 =
  requireEidoStorageLive(storage)
  storage.capacity

## Returns the byte distance between consecutive slots in a live descriptor.
proc eidoStorageStrideBytes*[T](storage: EidoStorage[T]): int64 =
  requireEidoStorageLive(storage)
  if storage.strideBytes < 0:
    raise newException(ValueError, "packed Storage has no byte stride")
  storage.strideBytes

## Returns the base byte address represented by one live Storage capability.
proc eidoStorageAddress*[T](storage: EidoStorage[T]): int64 =
  requireEidoStorageLive(storage)
  if storage.bitTail != 0 or storage.strideBytes < 0:
    raise newException(ValueError, "partial-bit Storage has no unrestricted byte address")
  int64(cast[uint](storage.data))

## Returns the address of one inline typed slot as an object identity.
## No allocation, reference ownership, or policy bookkeeping occurs here.
proc eidoStorageSlotIdentity*[T](storage: EidoStorage[T], index: int64): int64 {.inline.} =
  int64(eidoStorageSlotAddress(storage, index))

proc readPackedValue[T](storage: EidoStorage[T], index: int64): T
proc writePackedValue[T](storage: EidoStorage[T], index: int64, value: T)

## Reads one typed slot after live and bounds validation.
proc eidoStorageRead*[T](storage: EidoStorage[T], index: int64): T {.inline.} =
  if storage.strideBytes < 0: return readPackedValue(storage,index)
  let address = ordinarySlotAddress(storage, index)
  cast[ptr T](address)[]

## Writes one typed slot after live and bounds validation.
proc eidoStorageWrite*[T](storage: EidoStorage[T], index: int64, value: T) {.inline.} =
  if storage.strideBytes < 0:
    writePackedValue(storage,index,value)
    return
  let address = ordinarySlotAddress(storage, index)
  cast[ptr T](address)[] = value

## Releases or invalidates one releasable root storage capability.
proc eidoStorageRelease*[T](storage: var EidoStorage[T]) =
  requireEidoStorageLive(storage)
  if not storage.releasable:
    raise newException(
      AssertionDefect,
      "borrowed Storage views cannot release backing memory"
    )

  if storage.ownsMemory:
    if not storage.rawBlocks and storage.strideBytes > 0:
      var index = 0'i64
      while index < storage.capacity:
        let address = cast[uint](storage.data) +
          uint(index) * uint(storage.strideBytes)
        cast[ptr T](address)[] = default(T)
        inc index
    if not storage.data.isNil:
      if storage.allocationBase.isNil:
        releaseNativeBacking(storage.data)
      else:
        releaseNativeBacking(storage.allocationBase)

  storage.allocationBase = nil
  storage.data = nil
  storage.capacity = 0
  storage.strideBytes = 0
  storage.ownsMemory = false
  storage.releasable = false
  storage.rawBlocks = false
  storage.live = false
  storage.bitMetadata = 0

# Raw bit regions are LSB-first inside each byte. The existing byte descriptor
# continues to expose only full byte slots; all bit operations use exact extent.
proc eidoStorageCapacityBits*[T](storage: EidoStorage[T]): int64 =
  requireEidoStorageLive(storage)
  if storage.strideBytes < 0: return storage.packedExtent
  if storage.capacity > (high(int64) - int64(storage.bitTail)) div 8 div storage.strideBytes:
    raise newException(ValueError, "Storage bit capacity exceeds Int")
  storage.capacity * storage.strideBytes * 8 + int64(storage.bitTail)

proc eidoStorageStrideBits*[T](storage: EidoStorage[T]): int64 =
  requireEidoStorageLive(storage)
  if storage.strideBytes < 0: return storage.packedStride
  if storage.strideBytes > high(int64) div 8:
    raise newException(ValueError, "Storage bit stride exceeds Int")
  storage.strideBytes * 8

proc eidoStorageAllocateBits*(count: int64): EidoStorage[int8] =
  if count < 0: raise newException(ValueError, "negative Storage bit count")
  let whole = count div 8
  let tail = count mod 8
  result = eidoStorageAllocateRaw(whole + ord(tail != 0), 1)
  result.capacity = whole
  result.bitMetadata = uint32(tail) shl 24

proc requireEidoBitRange(storage: EidoStorage[int8], offset, count: int64) =
  if storage.strideBytes < 0:
    raise newException(ValueError, "raw bit access requires ordinary raw Storage")
  let total = eidoStorageCapacityBits(storage)
  if offset < 0 or count < 0 or offset > total or count > total - offset:
    raise newException(IndexDefect, "Storage bit range out of bounds")

proc eidoBitMask(width: int64): uint64 {.inline.} =
  if width == 64: high(uint64)
  else: (1'u64 shl int(width)) - 1'u64

# Exact-width byte transfers: no unaligned typed pointer dereference, no
# padding/guard-page overread. copyMem with constant size lowers to ordinary
# machine loads/stores on targets that support them. The canonical bit order
# is little endian even when the host is not.
proc loadBitBytes(bytes: ptr UncheckedArray[uint8], index, count: int): uint64 {.inline.} =
  when cpuEndian == littleEndian:
    case count
    of 1: result = uint64(bytes[index])
    of 2: copyMem(addr result, addr bytes[index], 2)
    of 3: copyMem(addr result, addr bytes[index], 3)
    of 4: copyMem(addr result, addr bytes[index], 4)
    of 5: copyMem(addr result, addr bytes[index], 5)
    of 6: copyMem(addr result, addr bytes[index], 6)
    of 7: copyMem(addr result, addr bytes[index], 7)
    of 8: copyMem(addr result, addr bytes[index], 8)
    else: discard
  else:
    for i in 0..<count:
      result = result or (uint64(bytes[index+i]) shl (i*8))

proc storeBitBytes(bytes: ptr UncheckedArray[uint8], index, count: int,
    value: uint64) {.inline.} =
  when cpuEndian == littleEndian:
    case count
    of 1: bytes[index] = uint8(value and 255)
    of 2: copyMem(addr bytes[index], unsafeAddr value, 2)
    of 3: copyMem(addr bytes[index], unsafeAddr value, 3)
    of 4: copyMem(addr bytes[index], unsafeAddr value, 4)
    of 5: copyMem(addr bytes[index], unsafeAddr value, 5)
    of 6: copyMem(addr bytes[index], unsafeAddr value, 6)
    of 7: copyMem(addr bytes[index], unsafeAddr value, 7)
    of 8: copyMem(addr bytes[index], unsafeAddr value, 8)
    else: discard
  else:
    for i in 0..<count:
      bytes[index+i] = uint8((value shr (i*8)) and 255)

proc readBitRangeUnchecked(storage: EidoStorage[int8], offset,count: int64): uint64 =
  if count == 0: return 0
  let bytes = cast[ptr UncheckedArray[uint8]](storage.data)
  let index = int(offset div 8)
  let shift = int(offset mod 8)
  # A <=64-bit range spans at most nine bytes. Read only the bytes
  # intersecting the requested range, including the last partial byte.
  let needed = (shift + int(count) + 7) div 8
  if needed == 9:
    result = (loadBitBytes(bytes,index,8) shr shift) or
      (uint64(bytes[index+8]) shl (64-shift))
  else:
    result = loadBitBytes(bytes,index,needed) shr shift
  result = result and eidoBitMask(count)

proc writeBitRangeUnchecked(storage: EidoStorage[int8], offset,count: int64, bits: uint64) =
  if count == 0: return
  let bytes = cast[ptr UncheckedArray[uint8]](storage.data)
  var index = int(offset div 8)
  let shift = offset mod 8
  var left = count
  var value = bits
  # Preserve only the surrounding bits in partially covered edge bytes.
  # Fully covered bytes never need a read-modify-write.
  if shift != 0:
    let take = min(8-shift,left)
    let mask = uint8(eidoBitMask(take) shl int(shift))
    let chunk = uint8((value and eidoBitMask(take)) shl int(shift))
    bytes[index] = (bytes[index] and not mask) or chunk
    value = value shr int(take)
    left -= take
    inc index
  let whole = int(left div 8)
  if whole > 0:
    storeBitBytes(bytes,index,whole,value)
    if whole == 8: return # Avoid a shift by 64.
    value = value shr (whole*8)
    inc index,whole
  let tail = left mod 8
  if tail > 0:
    let mask = uint8(eidoBitMask(tail))
    bytes[index] = (bytes[index] and not mask) or uint8(value and uint64(mask))

proc eidoStorageReadBits*(storage: EidoStorage[int8], offset,count: int64): int64 =
  requireEidoBitRange(storage, offset, count)
  if count > 64: raise newException(ValueError, "readBits supports at most 64 bits")
  cast[int64](readBitRangeUnchecked(storage, offset, count))

proc eidoStorageWriteBits*(storage: EidoStorage[int8], offset,count,value: int64) =
  requireEidoBitRange(storage, offset, count)
  if count > 64: raise newException(ValueError, "writeBits supports at most 64 bits")
  let raw = cast[uint64](value)
  if (raw and not eidoBitMask(count)) != 0:
    raise newException(ValueError, "value exceeds Storage bit range width")
  writeBitRangeUnchecked(storage, offset, count, raw)

proc eidoStorageReadBit*(storage: EidoStorage[int8], offset: int64): bool =
  eidoStorageReadBits(storage, offset, 1) != 0

proc eidoStorageWriteBit*(storage: EidoStorage[int8], offset: int64, value: bool) =
  eidoStorageWriteBits(storage, offset, 1, int64(ord(value)))

proc eidoStorageFillBits*(storage: EidoStorage[int8], offset,count: int64, value: bool) =
  requireEidoBitRange(storage, offset, count)
  var done = 0'i64
  while done < count:
    let n = min(64'i64, count-done)
    writeBitRangeUnchecked(storage, offset+done, n, if value: high(uint64) else: 0'u64)
    done += n

proc eidoStorageCopyBits*(source: EidoStorage[int8], sourceOffset: int64,
    destination: EidoStorage[int8], destinationOffset,count: int64) =
  requireEidoBitRange(source, sourceOffset, count)
  requireEidoBitRange(destination, destinationOffset, count)
  if count == 0: return
  # memmove semantics for overlapping ranges, including differently based
  # borrowed descriptors. Compare byte address and intra-byte position.
  let a = cast[uint](source.data) + uint(sourceOffset div 8)
  let b = cast[uint](destination.data) + uint(destinationOffset div 8)
  if b > a or (b == a and destinationOffset mod 8 > sourceOffset mod 8):
    var left = count
    while left > 0:
      let n = min(64'i64, left)
      left -= n
      let bits = readBitRangeUnchecked(source, sourceOffset+left, n)
      writeBitRangeUnchecked(destination, destinationOffset+left, n, bits)
  else:
    var done = 0'i64
    while done < count:
      let n = min(64'i64, count-done)
      let bits = readBitRangeUnchecked(source, sourceOffset+done, n)
      writeBitRangeUnchecked(destination, destinationOffset+done, n, bits)
      done += n

# Packed values use a canonical bit encoding, independent of host integer
# padding and byte order. No allocation occurs when reading/writing a value.
proc packedExtent(count,width,stride:int64): int64 =
  if count < 0 or width <= 0 or stride < width:
    raise newException(ValueError, "invalid packed Storage shape")
  if count == 0: return 0
  if count-1 > (high(int64)-width) div stride:
    raise newException(ValueError, "packed Storage size exceeds Int")
  (count-1)*stride+width

proc packedDescriptor[T](raw:EidoStorage[int8],offset,count,width,stride:int64,
    owns:bool): EidoStorage[T] =
  let extent = packedExtent(count,width,stride)
  requireEidoBitRange(raw,offset,extent)
  if width > int64(sizeof(T))*8 or width > int64(packedWidthMask):
    raise newException(ValueError,"packed representation exceeds carrier or descriptor limit")
  result.data = cast[ptr UncheckedArray[T]](cast[uint](raw.data) + uint(offset div 8))
  result.capacity = count
  result.ownsMemory = owns
  result.releasable = owns
  result.live = true
  result.rawBlocks = false
  result.allocationBase = raw.allocationBase
  result.strideBytes = -stride
  result.bitMetadata = uint32(width) or (uint32(offset mod 8) shl 21)

proc eidoStorageAllocatePacked*[T](count,width:int64): EidoStorage[T] =
  let extent = packedExtent(count,width,width)
  let raw = eidoStorageAllocateBits(extent)
  packedDescriptor[T](raw,0,count,width,width,true)

proc eidoStorageViewBits*[T](raw:EidoStorage[int8],offset,count,width,stride:int64): EidoStorage[T] =
  packedDescriptor[T](raw,offset,count,width,stride,false)

proc valueRaw[T](value:T,width:int64): uint64 {.inline.} =
  when T is bool: result = uint64(ord(value))
  elif sizeof(T) == 1: result = uint64(cast[uint8](value))
  elif sizeof(T) == 2: result = uint64(cast[uint16](value))
  elif sizeof(T) == 4: result = uint64(cast[uint32](value))
  else: result = cast[uint64](value)
  result = result and eidoBitMask(width)

proc valueFromRaw[T](bits:uint64,width:int64): T {.inline.} =
  var raw = bits and eidoBitMask(width)
  when T is SomeSignedInt:
    if (raw and (1'u64 shl int(width-1))) != 0:
      raw = raw or not eidoBitMask(width)
  when T is bool: raw != 0
  elif sizeof(T) == 1: cast[T](uint8(raw and 255'u64))
  elif sizeof(T) == 2: cast[T](uint16(raw and 65535'u64))
  elif sizeof(T) == 4: cast[T](uint32(raw and 0xffffffff'u64))
  else: cast[T](raw)

proc readPackedValue[T](storage:EidoStorage[T],index:int64): T =
  requireEidoStorageLive(storage)
  requireEidoStorageIndex(storage,index)
  let raw = eidoStorageRaw(storage)
  let offset = storage.packedOffset+index*storage.packedStride
  let width = storage.packedWidth
  when T is array:
    var done = 0'i64
    while done < width:
      let n = min(8'i64,width-done)
      result[int(done div 8)] = uint8(readBitRangeUnchecked(raw,offset+done,n))
      done += n
  elif T is SomeInteger or T is SomeFloat or T is bool:
    result = valueFromRaw[T](readBitRangeUnchecked(raw,offset,width),width)
  else:
    raise newException(ValueError,"packed access requires a reference-free value")

proc writePackedValue[T](storage:EidoStorage[T],index:int64,value:T) =
  requireEidoStorageLive(storage)
  requireEidoStorageIndex(storage,index)
  let raw = eidoStorageRaw(storage)
  let offset = storage.packedOffset+index*storage.packedStride
  let width = storage.packedWidth
  when T is array:
    var done = 0'i64
    while done < width:
      let n = min(8'i64,width-done)
      writeBitRangeUnchecked(raw,offset+done,n,uint64(value[int(done div 8)]))
      done += n
  elif T is SomeInteger or T is SomeFloat or T is bool:
    writeBitRangeUnchecked(raw,offset,width,valueRaw(value,width))
  else:
    raise newException(ValueError,"packed access requires a reference-free value")

# Typed byte-aligned custom values also enforce their logical width when a
# borrowed raw view contains arbitrary padding. Signed values are normalized
# on read; signed padding on ordinary writes follows the carrier's ABI.
proc eidoStorageReadValue*[T](storage:EidoStorage[T],index,width:int64): T =
  when T is SomeInteger or T is SomeFloat or T is bool:
    if storage.strideBytes < 0: return readPackedValue(storage,index)
    when T is bool:
      let address = eidoStorageSlotAddress(storage,index)
      result = (cast[ptr uint8](address)[] and 1'u8) != 0
    else:
      result = valueFromRaw[T](valueRaw(eidoStorageRead(storage,index),width),width)
  else:
    result = eidoStorageRead(storage,index)
    when T is array:
      if width mod 8 != 0:
        result[^1] = result[^1] and uint8(eidoBitMask(width mod 8))

proc eidoStorageWriteValue*[T](storage:EidoStorage[T],index:int64,value:T,width:int64) =
  eidoStorageWrite(storage,index,value)

# Validated packed class-field offsets. No typed pointer to a sub-byte field.
proc eidoReadLayoutBits*[T](address,offset,width: int64): T =
  let raw = eidoStorageBorrowAddress(address, (offset+width+7) div 8, 1)
  let view = eidoStorageViewBits[T](raw, offset, 1, width, width)
  eidoStorageRead(view, 0)

proc eidoWriteLayoutBits*[T](address,offset,width: int64, value:T) =
  let raw = eidoStorageBorrowAddress(address, (offset+width+7) div 8, 1)
  let view = eidoStorageViewBits[T](raw, offset, 1, width, width)
  eidoStorageWrite(view, 0, value)
