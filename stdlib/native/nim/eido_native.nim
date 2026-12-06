## Nim-backend implementation of Eido's initial platform native ABI.
## These procedures are backend support for stdlib Eido declarations, not source-language semantics.

import std/[os, syncio, options, math, bitops]
import eido_native_sockets
export eido_native_sockets
when not defined(nimscript):
  import eido_native_files
  export eido_native_files
  import eido_native_concurrency
  export eido_native_concurrency

## Returns the number of user command-line arguments for Process.argumentCount().
proc eido_native_method_Process_argumentCount*(): int64 =
  int64(paramCount())

## Compatibility export for top-level native-function conformance coverage.
proc eido_native_platformArgumentCount*(): int64 =
  eido_native_method_Process_argumentCount()

## Returns one zero-based user command-line argument for Process.argument().
proc eido_native_method_Process_argument*(index: int64): string =
  paramStr(int(index) + 1)

## Compatibility export for top-level native-function conformance coverage.
proc eido_native_platformArgument*(index: int64): string =
  eido_native_method_Process_argument(index)

## Writes one line to standard output for Console.writeLine().
proc eido_native_method_Console_writeLine*(value: string) =
  when defined(nimscript):
    echo value
  else:
    stdout.writeLine(value)

## Compatibility export for top-level native-function conformance coverage.
proc eido_native_platformWriteLine*(value: string) =
  eido_native_method_Console_writeLine(value)

## Writes one line to standard error for Console.errorLine().
proc eido_native_method_Console_errorLine*(value: string) =
  when defined(nimscript):
    echo value
  else:
    stderr.writeLine(value)

## Compatibility export for top-level native-function conformance coverage.
proc eido_native_platformErrorLine*(value: string) =
  eido_native_method_Console_errorLine(value)

## Terminates the current process for Process.exit().
proc eido_native_method_Process_exit*(code: int64) =
  quit(int(code))

## Compatibility export for top-level native-function conformance coverage.
proc eido_native_platformExit*(code: int64) =
  eido_native_method_Process_exit(code)


## Resource-group state uses the same short world-aware scheduler lock.
proc eido_native_method_NativeResources_acquire*() =
  when not defined(nimscript) and compileOption("threads"):
    eido_native_method_NativeScheduler_acquire()

## Releases the short resource-group state lock.
proc eido_native_method_NativeResources_release*() =
  when not defined(nimscript) and compileOption("threads"):
    eido_native_method_NativeScheduler_release()

## Resource scopes follow logical task migration, not worker thread identity.
proc eido_native_method_NativeResources_currentId*(): int64 =
  when not defined(nimscript) and compileOption("threads"):
    eido_native_method_NativeScheduler_currentId()
  else: -1'i64

## Retry a busy resource without retaining a scheduler lock.
proc eido_native_method_NativeResources_pause*(milliseconds: int64) =
  sleep(int(milliseconds))

## Preserve original task failure while reporting an independent cleanup error.
proc eido_native_method_NativeResources_reportCleanupFailure*(status: int64) =
  when defined(nimscript): echo "Eido resource cleanup failed: ", status
  else: stderr.writeLine("Eido resource cleanup failed: ", status)

## Short critical section for file handle leases.
proc eido_native_method_NativeFiles_lock*() =
  eido_native_method_NativeResources_acquire()

## Releases the file lease state lock before any native I/O.
proc eido_native_method_NativeFiles_unlock*() =
  eido_native_method_NativeResources_release()

## Short critical section for buffer ownership and lease state.
proc eido_native_method_NativeBuffers_lock*() =
  eido_native_method_NativeResources_acquire()

## Releases the buffer state lock before any provider callback.
proc eido_native_method_NativeBuffers_unlock*() =
  eido_native_method_NativeResources_release()

## Indexed convenience access is a checked programming contract.
proc eido_native_method_NativeBuffers_invalidAccess*() =
  raise newException(AssertionDefect, "Eido ByteBuffer access outside usable initialized bytes")

# Numeric SDK: generic machine-representation bridge. Logical widths are
# supplied by the typed compiler; physical carriers are backend implementation.
proc eidoNumericFailure(message: string) {.noreturn.} =
  raise newException(ValueError, "Eido numeric: " & message)

proc eidoNumericMask(width: int64): uint64 {.inline.} =
  if width == 64: high(uint64)
  else: (1'u64 shl int(width)) - 1'u64

proc eidoNumericRaw[T](value: T, width: int64): uint64 {.inline.} =
  when T is bool: result = uint64(ord(value))
  elif T is float64: result = cast[uint64](value)
  elif sizeof(T) == 1: result = uint64(cast[uint8](value))
  elif sizeof(T) == 2: result = uint64(cast[uint16](value))
  elif sizeof(T) == 4: result = uint64(cast[uint32](value))
  else: result = cast[uint64](value)
  result = result and eidoNumericMask(width)

proc eidoNumericFromRaw[T](bits: uint64, width: int64): T {.inline.} =
  var raw = bits and eidoNumericMask(width)
  when T is SomeSignedInt:
    if (raw and (1'u64 shl int(width-1))) != 0:
      raw = raw or not eidoNumericMask(width)
  when T is bool: raw != 0
  elif sizeof(T) == 1: cast[T](uint8(raw and 255'u64))
  elif sizeof(T) == 2: cast[T](uint16(raw and 65535'u64))
  elif sizeof(T) == 4: cast[T](uint32(raw and 0xffffffff'u64))
  else: cast[T](raw)

proc eidoMagnitude[T: SomeInteger](value: T): tuple[negative: bool, magnitude: uint64] {.inline.} =
  when T is SomeSignedInt:
    if value < 0:
      return (true, uint64(-(int64(value)+1))+1'u64)
  (false, uint64(value))

proc eidoNumericIntLimit[T](width: int64, negative: bool): uint64 {.inline.} =
  when T is SomeSignedInt:
    let sign = 1'u64 shl int(width-1)
    if negative: sign else: sign-1
  else:
    if negative: 0'u64 else: eidoNumericMask(width)

proc eidoNumericTryMagnitude[T](negative: bool, magnitude: uint64, width: int64): Option[T] =
  if magnitude > eidoNumericIntLimit[T](width,negative): return none(T)
  let bits = if negative: 0'u64 - magnitude else: magnitude
  some(eidoNumericFromRaw[T](bits,width))

proc eidoFloatMagnitude(x: float64): Option[tuple[negative: bool,magnitude:uint64]] =
  if classify(x) in {fcNan,fcInf,fcNegInf} or abs(x) >= 18446744073709551616.0 or trunc(x) != x:
    return none(tuple[negative:bool,magnitude:uint64])
  some((x < 0.0, uint64(abs(x))))

proc eidoNumericConvert_tryExact*[S,T](value:S, sw,tw:int64): Option[T] =
  when S is T:
    if sw == tw: return some(value)
  when S is SomeInteger and T is SomeInteger:
    let m = eidoMagnitude(value)
    eidoNumericTryMagnitude[T](m.negative,m.magnitude,tw)
  elif S is SomeFloat and T is SomeInteger:
    let m = eidoFloatMagnitude(float64(value))
    if m.isNone: none(T)
    else: eidoNumericTryMagnitude[T](m.get().negative,m.get().magnitude,tw)
  elif S is SomeInteger and T is SomeFloat:
    let m = eidoMagnitude(value)
    let f = T(value)
    let actual = eidoFloatMagnitude(float64(f))
    if actual.isNone or actual.get() != m: none(T)
    else: some(f)
  elif S is SomeFloat and T is SomeFloat:
    let f = T(value)
    if classify(value) == fcNan or float64(f) != float64(value): none(T)
    else: some(f)
  elif S is bool and T is bool: some(value)
  else:
    {.error: "unsupported exact numeric conversion".}

proc eidoNumericConvert_exact*[S,T](value:S,sw,tw:int64): T {.inline.} =
  # Lossless integer widening needs no range check or Option construction.
  when S is SomeSignedInt and T is SomeSignedInt:
    if tw >= sw: return T(value)
  elif S is SomeUnsignedInt and T is SomeUnsignedInt:
    if tw >= sw: return T(value)
  elif S is SomeUnsignedInt and T is SomeSignedInt:
    if tw > sw: return T(value)
  let converted = eidoNumericConvert_tryExact[S,T](value,sw,tw)
  if converted.isNone: eidoNumericFailure("inexact or out-of-range conversion")
  converted.get()

proc eidoNumericConvert_saturating*[S,T](value:S,sw,tw:int64): T =
  let m = eidoMagnitude(value)
  let mag = min(m.magnitude,eidoNumericIntLimit[T](tw,m.negative))
  eidoNumericTryMagnitude[T](m.negative,mag,tw).get()

proc eidoNumericConvert_truncateBits*[S,T](value:S,sw,tw:int64): T =
  let m = eidoMagnitude(value)
  let raw = if m.negative: 0'u64-m.magnitude else: m.magnitude
  eidoNumericFromRaw[T](raw,tw)

proc eidoNumericRoundedInteger(x: float64, rounding: int64): float64 =
  case rounding
  of 0: trunc(x)
  of 1: floor(x)
  of 2: ceil(x)
  of 3:
    let lower = floor(x)
    let fraction = x - lower
    if fraction < 0.5: lower
    elif fraction > 0.5: lower + 1.0
    elif floor(lower / 2.0) * 2.0 == lower: lower
    else: lower + 1.0
  else: eidoNumericFailure("invalid rounding policy")

proc eidoNextFloat[T:SomeFloat](value:T, upward:bool, width:int64): T =
  let x = float64(value)
  if classify(x) == fcNan or (upward and x == Inf) or (not upward and x == NegInf):
    return value
  if x == 0.0:
    return eidoNumericFromRaw[T](if upward: 1'u64 else: (1'u64 shl int(width-1)) or 1'u64,width)
  var raw = eidoNumericRaw(value,width)
  if (x > 0.0) == upward: inc raw
  else: dec raw
  eidoNumericFromRaw[T](raw,width)

proc eidoNumericConvert_tryRounded*[S,T](value:S,rounding,sw,tw:int64): Option[T] =
  if rounding < 0 or rounding > 3: eidoNumericFailure("invalid rounding policy")
  when S is T:
    if sw == tw: return some(value)
  when S is SomeFloat and T is SomeInteger:
    if classify(value) in {fcNan,fcInf,fcNegInf}: return none(T)
    eidoNumericConvert_tryExact[float64,T](eidoNumericRoundedInteger(float64(value),rounding),64,tw)
  elif S is SomeInteger and T is SomeFloat:
    let m = eidoMagnitude(value)
    let nearest = T(value)
    let f = float64(nearest)
    let actual = eidoFloatMagnitude(f)
    # A finite integer rounds only to an integral float. The only possible
    # failed magnitude extraction is rounding up to 2^64 (or inf).
    let magAbove = actual.isNone or actual.get().magnitude > m.magnitude
    let magBelow = actual.isSome and actual.get().magnitude < m.magnitude
    let above = if m.negative: magBelow else: magAbove
    let below = if m.negative: magAbove else: magBelow
    let down = (rounding == 1 or (rounding == 0 and not m.negative)) and above
    let up = (rounding == 2 or (rounding == 0 and m.negative)) and below
    some(if down: eidoNextFloat(nearest,false,tw) elif up: eidoNextFloat(nearest,true,tw) else: nearest)
  elif S is SomeFloat and T is SomeFloat:
    let nearest = T(value)
    let x = float64(value)
    let f = float64(nearest)
    let down = (rounding == 1 or (rounding == 0 and x >= 0.0)) and f > x
    let up = (rounding == 2 or (rounding == 0 and x < 0.0)) and f < x
    some(if down: eidoNextFloat(nearest,false,tw) elif up: eidoNextFloat(nearest,true,tw) else: nearest)
  else:
    {.error: "unsupported rounded numeric conversion".}

proc eidoNumericConvert_rounded*[S,T](value:S,rounding,sw,tw:int64): T =
  let converted = eidoNumericConvert_tryRounded[S,T](value,rounding,sw,tw)
  if converted.isNone: eidoNumericFailure("rounded conversion outside destination range")
  converted.get()

proc eidoNumericBitCast_convert*[S,T](value:S,sw,tw:int64): T =
  eidoNumericFromRaw[T](eidoNumericRaw(value,sw),tw)

proc eidoNumericBits_toBits*[T](value:T,width:int64): int64 {.inline.} =
  cast[int64](eidoNumericRaw(value,width))
proc eidoNumericBits_fromBits*[T](bits:int64,width:int64): T =
  let raw = cast[uint64](bits)
  if (raw and not eidoNumericMask(width)) != 0:
    eidoNumericFailure("bit pattern exceeds destination width")
  eidoNumericFromRaw[T](raw,width)

proc eidoNumericBits_andBits*[T](a,b:T,width:int64): T =
  eidoNumericFromRaw[T](eidoNumericRaw(a,width) and eidoNumericRaw(b,width),width)
proc eidoNumericBits_orBits*[T](a,b:T,width:int64): T =
  eidoNumericFromRaw[T](eidoNumericRaw(a,width) or eidoNumericRaw(b,width),width)
proc eidoNumericBits_xorBits*[T](a,b:T,width:int64): T =
  eidoNumericFromRaw[T](eidoNumericRaw(a,width) xor eidoNumericRaw(b,width),width)
proc eidoNumericBits_notBits*[T](value:T,width:int64): T =
  eidoNumericFromRaw[T](not eidoNumericRaw(value,width),width)

proc eidoNumericCheckShift(count,width:int64) =
  if count < 0 or count >= width: eidoNumericFailure("shift count outside representation width")
proc eidoNumericBits_shiftLeft*[T](value:T,count,width:int64): T =
  eidoNumericCheckShift(count,width)
  eidoNumericFromRaw[T](eidoNumericRaw(value,width) shl int(count),width)
proc eidoNumericBits_shiftRightLogical*[T](value:T,count,width:int64): T =
  eidoNumericCheckShift(count,width)
  eidoNumericFromRaw[T](eidoNumericRaw(value,width) shr int(count),width)
proc eidoNumericBits_shiftRightArithmetic*[T](value:T,count,width:int64): T =
  eidoNumericCheckShift(count,width)
  let raw = eidoNumericRaw(value,width)
  var shifted = raw shr int(count)
  if count != 0 and (raw and (1'u64 shl int(width-1))) != 0:
    shifted = shifted or (eidoNumericMask(width) xor eidoNumericMask(width-count))
  eidoNumericFromRaw[T](shifted,width)
proc eidoNumericBits_rotateLeft*[T](value:T,count,width:int64): T =
  if count < 0: eidoNumericFailure("negative rotation")
  let n = count mod width
  let raw = eidoNumericRaw(value,width)
  if n == 0: return value
  eidoNumericFromRaw[T]((raw shl int(n)) or (raw shr int(width-n)),width)
proc eidoNumericBits_rotateRight*[T](value:T,count,width:int64): T =
  if count < 0: eidoNumericFailure("negative rotation")
  eidoNumericBits_rotateLeft[T](value,(width-count mod width) mod width,width)

proc eidoNumericCheckRange(offset,width,total:int64) =
  if offset < 0 or width < 0 or offset > total or width > total-offset:
    eidoNumericFailure("bit range outside representation width")
proc eidoNumericBits_extract*[T](value:T,offset,width,total:int64): int64 =
  eidoNumericCheckRange(offset,width,total)
  if width == 0: return 0
  cast[int64]((eidoNumericRaw(value,total) shr int(offset)) and eidoNumericMask(width))
proc eidoNumericBits_insert*[T](value:T,offset,width,bits,total:int64): T =
  eidoNumericCheckRange(offset,width,total)
  let raw = cast[uint64](bits)
  let mask = eidoNumericMask(width)
  if (raw and not mask) != 0: eidoNumericFailure("inserted bits exceed field width")
  if width == 0: return value
  eidoNumericFromRaw[T]((eidoNumericRaw(value,total) and not (mask shl int(offset))) or (raw shl int(offset)),total)
proc eidoNumericBits_countOnes*[T](value:T,width:int64): int64 =
  int64(countSetBits(eidoNumericRaw(value,width)))
proc eidoNumericBits_leadingZeros*[T](value:T,width:int64): int64 =
  let raw = eidoNumericRaw(value,width)
  if raw == 0: width
  else: int64(countLeadingZeroBits(raw)) - (64-width)
proc eidoNumericBits_trailingZeros*[T](value:T,width:int64): int64 =
  let raw = eidoNumericRaw(value,width)
  if raw == 0: width
  else: int64(countTrailingZeroBits(raw))

# Wide opaque values are byte arrays with canonical little-endian bit order.
# These operations reuse native byte/word computation; no managed boxing.
proc eidoWideNormalize[T](value: var T, width: int64) {.inline.} =
  if width mod 8 != 0:
    value[^1] = value[^1] and uint8(eidoNumericMask(width mod 8))

proc eidoWideBits_andBits*[T](a,b:T,width:int64): T =
  for i in 0..<a.len: result[i] = a[i] and b[i]
  eidoWideNormalize(result,width)
proc eidoWideBits_orBits*[T](a,b:T,width:int64): T =
  for i in 0..<a.len: result[i] = a[i] or b[i]
  eidoWideNormalize(result,width)
proc eidoWideBits_xorBits*[T](a,b:T,width:int64): T =
  for i in 0..<a.len: result[i] = a[i] xor b[i]
  eidoWideNormalize(result,width)
proc eidoWideBits_notBits*[T](value:T,width:int64): T =
  for i in 0..<value.len: result[i] = not value[i]
  eidoWideNormalize(result,width)
proc eidoWideBits_fromBits*[T](bits:int64,width:int64): T =
  let raw = cast[uint64](bits)
  for i in 0..<8: result[i] = uint8((raw shr (i*8)) and 255'u64)
proc eidoWideBits_extract*[T](value:T,offset,width,total:int64): int64 =
  eidoNumericCheckRange(offset,width,total)
  if width > 64: eidoNumericFailure("extract supports at most 64 bits")
  var raw = 0'u64
  var done = 0'i64
  while done < width:
    let at = offset+done
    let n = min(width-done,8-at mod 8)
    raw = raw or (((uint64(value[int(at div 8)]) shr int(at mod 8)) and eidoNumericMask(n)) shl int(done))
    done += n
  cast[int64](raw)
proc eidoWideBits_insert*[T](value:T,offset,width,bits,total:int64): T =
  eidoNumericCheckRange(offset,width,total)
  if width > 64: eidoNumericFailure("insert supports at most 64 bits")
  let raw = cast[uint64](bits)
  if (raw and not eidoNumericMask(width)) != 0:
    eidoNumericFailure("inserted bits exceed field width")
  result = value
  var done = 0'i64
  while done < width:
    let at = offset+done
    let n = min(width-done,8-at mod 8)
    let mask = uint8(eidoNumericMask(n) shl int(at mod 8))
    let i = int(at div 8)
    result[i] = (result[i] and not mask) or uint8(((raw shr int(done)) and eidoNumericMask(n)) shl int(at mod 8))
    done += n
  eidoWideNormalize(result,total)

proc eidoWideBits_shiftLeft*[T](value:T,count,width:int64): T =
  eidoNumericCheckShift(count,width)
  let bytes = int(count div 8)
  let bits = int(count mod 8)
  for i in bytes..<value.len:
    let src = i-bytes
    result[i] = uint8((uint16(value[src]) shl bits) and 255'u16)
    if bits != 0 and src > 0:
      result[i] = result[i] or (value[src-1] shr (8-bits))
  eidoWideNormalize(result,width)
proc eidoWideBits_shiftRightLogical*[T](value:T,count,width:int64): T =
  eidoNumericCheckShift(count,width)
  let bytes = int(count div 8)
  let bits = int(count mod 8)
  for i in 0..<value.len-bytes:
    let src = i+bytes
    result[i] = value[src] shr bits
    if bits != 0 and src+1 < value.len:
      result[i] = result[i] or uint8((uint16(value[src+1]) shl (8-bits)) and 255'u16)
  eidoWideNormalize(result,width)
proc eidoWideBits_shiftRightArithmetic*[T](value:T,count,width:int64): T =
  result = eidoWideBits_shiftRightLogical(value,count,width)
  if eidoWideBits_extract(value,width-1,1,width) != 0:
    var start = width-count
    while start < width:
      let n = min(width-start,8-start mod 8)
      let i = int(start div 8)
      result[i] = result[i] or uint8(eidoNumericMask(n) shl int(start mod 8))
      start += n
proc eidoWideBits_rotateLeft*[T](value:T,count,width:int64): T =
  if count < 0: eidoNumericFailure("negative rotation")
  let n = count mod width
  if n == 0: return value
  eidoWideBits_orBits(eidoWideBits_shiftLeft(value,n,width),
    eidoWideBits_shiftRightLogical(value,width-n,width),width)
proc eidoWideBits_rotateRight*[T](value:T,count,width:int64): T =
  if count < 0: eidoNumericFailure("negative rotation")
  eidoWideBits_rotateLeft(value,(width-count mod width) mod width,width)
proc eidoWideBits_countOnes*[T](value:T,width:int64): int64 =
  for b in value: result += int64(countSetBits(b))
proc eidoWideBits_leadingZeros*[T](value:T,width:int64): int64 =
  result = width
  for i in countdown(value.high,0):
    if value[i] != 0:
      return width - int64(i*8 + 8 - countLeadingZeroBits(value[i]))
proc eidoWideBits_trailingZeros*[T](value:T,width:int64): int64 =
  for i,b in value:
    if b != 0: return int64(i*8+countTrailingZeroBits(b))
  width
proc eidoWideBitCast_convert*[S,T](value:S,sw,tw:int64): T =
  for i in 0..<value.len: result[i] = value[i]
  eidoWideNormalize(result,tw)

# General deterministic hash/equality primitives. Unsigned operations wrap
# modulo 2^64; equivalent floating keys share a hash (including signed zero
# and canonicalized NaNs). Not a cryptographic or adversarially keyed hash.
proc eidoHashMix*(input: uint64): int64 {.inline.} =
  var h = input
  h = (h xor (h shr 30)) * 0xbf58476d1ce4e5b9'u64
  h = (h xor (h shr 27)) * 0x94d049bb133111eb'u64
  cast[int64](h xor (h shr 31))

proc eidoHashScalar*[T](value: T, width: int64): int64 {.inline.} =
  when T is SomeFloat:
    if value == T(0): return eidoHashMix(0)
    if value != value: return eidoHashMix(0x7ff8000000000000'u64)
  eidoHashMix(eidoNumericRaw(value, width))

proc eidoEqualScalar*[T](a,b: T): bool {.inline.} =
  when T is SomeFloat: a == b or (a != a and b != b)
  else: a == b
