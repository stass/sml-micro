(* The integer structures of design 4 ("Numbers"): `Int` (also `I32`),
   `I8`, `I16` and `I64` after SML's INTEGER signature, `U8` to `U64`
   after its WORD signature.  The arithmetic and ordering themselves are
   the overloaded operators, which no structure names again (design 4,
   "What each operator means").  Each structure declares its type last, so
   `int` in its body is still the initial `int`.

   The native operations are primitives (design 8, "Primitives"), bound
   by name: by design 4's conversion naming rule, `toInt` and `fromInt`
   fault with `Overflow` when the value does not fit, and `toU16` and its
   siblings return `option`.  `quot` and `rem` are the signed structures',
   the bit operations and the named shifts (`shiftLeft`, `shiftRight`,
   `shiftRightArithmetic`, by a `word` count, total) the unsigned ones',
   as in SML.  `~` and `abs` are the overloaded initial names, each
   bound at the structure's type, so the binding is the primitive
   itself; a `val` is not recursive, so `abs` on its right is the
   initial one.

   The large type is `i64` in a signed structure and `u64` in an unsigned
   one: `toLarge` widens to it, a signed `fromLarge` converts back and
   faults as `fromInt` does, and `truncate` keeps the low bits of it.
   An unsigned structure has no `fromLarge`, since SML's keeps the low
   bits (design 4, "Numbers").  In `I64` and `U64` they are the identity.

   A signed structure's `toBits` gives its value's two's-complement
   pattern as the unsigned type of its width, and `fromBits` reads such a
   pattern back with the sign.  Each is the conversion that keeps the low
   bits, as `truncate` is, between types of one width, so it keeps every
   bit and never faults; an unsigned `fromInt` faults on a negative
   value (design 4, "Numbers").

   Left out: `toString`, `fromString`, `fmt` and `scan`, which need
   `String`.  The structures repeat one text per type (tracker
   basis_integer_structures_repeat). *)

structure Int = struct
  val precision = SOME 32
  val minInt = SOME (~2147483648 : int)
  val maxInt = SOME (2147483647 : int)
  fun compare (x : int, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : int, y) = if y < x then y else x
  fun max (x : int, y) = if x < y then y else x
  fun sign (x : int) = if x < 0 then ~1 else if 0 < x then 1 else 0
  fun sameSign (x, y) = sign x = sign y
  fun toInt (x : int) = x
  fun fromInt (x : int) = x
  val toI8 = Primitive.i32ToI8Option
  val toI16 = Primitive.i32ToI16Option
  val toI64 = Primitive.i32ToI64Option
  val toU8 = Primitive.i32ToU8Option
  val toU16 = Primitive.i32ToU16Option
  val toU32 = Primitive.i32ToU32Option
  val toU64 = Primitive.i32ToU64Option
  val toLarge = Primitive.i32ToI64
  val fromLarge = Primitive.i64ToI32
  val truncate = Primitive.i64ToI32Truncate
  val toBits = Primitive.i32ToU32Truncate
  val fromBits = Primitive.u32ToI32Truncate
  val quot = Primitive.quotI32
  val rem = Primitive.remI32
  val abs : i32 -> i32 = abs
  val ~ : i32 -> i32 = ~
  type int = int
end

structure I32 = Int

structure I8 = struct
  val precision = SOME 8
  val minInt = SOME (~128 : i8)
  val maxInt = SOME (127 : i8)
  fun compare (x : i8, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : i8, y) = if y < x then y else x
  fun max (x : i8, y) = if x < y then y else x
  fun sign (x : i8) = if x < 0 then ~1 else if 0 < x then 1 else 0
  fun sameSign (x, y) = sign x = sign y
  val toInt = Primitive.i8ToI32
  val fromInt = Primitive.i32ToI8
  val toI16 = Primitive.i8ToI16Option
  val toI32 = Primitive.i8ToI32Option
  val toI64 = Primitive.i8ToI64Option
  val toU8 = Primitive.i8ToU8Option
  val toU16 = Primitive.i8ToU16Option
  val toU32 = Primitive.i8ToU32Option
  val toU64 = Primitive.i8ToU64Option
  val toLarge = Primitive.i8ToI64
  val fromLarge = Primitive.i64ToI8
  val truncate = Primitive.i64ToI8Truncate
  val toBits = Primitive.i8ToU8Truncate
  val fromBits = Primitive.u8ToI8Truncate
  val quot = Primitive.quotI8
  val rem = Primitive.remI8
  val abs : i8 -> i8 = abs
  val ~ : i8 -> i8 = ~
  type int = i8
end

structure I16 = struct
  val precision = SOME 16
  val minInt = SOME (~32768 : i16)
  val maxInt = SOME (32767 : i16)
  fun compare (x : i16, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : i16, y) = if y < x then y else x
  fun max (x : i16, y) = if x < y then y else x
  fun sign (x : i16) = if x < 0 then ~1 else if 0 < x then 1 else 0
  fun sameSign (x, y) = sign x = sign y
  val toInt = Primitive.i16ToI32
  val fromInt = Primitive.i32ToI16
  val toI8 = Primitive.i16ToI8Option
  val toI32 = Primitive.i16ToI32Option
  val toI64 = Primitive.i16ToI64Option
  val toU8 = Primitive.i16ToU8Option
  val toU16 = Primitive.i16ToU16Option
  val toU32 = Primitive.i16ToU32Option
  val toU64 = Primitive.i16ToU64Option
  val toLarge = Primitive.i16ToI64
  val fromLarge = Primitive.i64ToI16
  val truncate = Primitive.i64ToI16Truncate
  val toBits = Primitive.i16ToU16Truncate
  val fromBits = Primitive.u16ToI16Truncate
  val quot = Primitive.quotI16
  val rem = Primitive.remI16
  val abs : i16 -> i16 = abs
  val ~ : i16 -> i16 = ~
  type int = i16
end

structure I64 = struct
  val precision = SOME 64
  val minInt = SOME (~9223372036854775808 : i64)
  val maxInt = SOME (9223372036854775807 : i64)
  fun compare (x : i64, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : i64, y) = if y < x then y else x
  fun max (x : i64, y) = if x < y then y else x
  fun sign (x : i64) = if x < 0 then ~1 else if 0 < x then 1 else 0
  fun sameSign (x, y) = sign x = sign y
  val toInt = Primitive.i64ToI32
  val fromInt = Primitive.i32ToI64
  val toI8 = Primitive.i64ToI8Option
  val toI16 = Primitive.i64ToI16Option
  val toI32 = Primitive.i64ToI32Option
  val toU8 = Primitive.i64ToU8Option
  val toU16 = Primitive.i64ToU16Option
  val toU32 = Primitive.i64ToU32Option
  val toU64 = Primitive.i64ToU64Option
  fun toLarge (x : i64) = x
  fun fromLarge (x : i64) = x
  fun truncate (x : i64) = x
  val toBits = Primitive.i64ToU64Truncate
  val fromBits = Primitive.u64ToI64Truncate
  val quot = Primitive.quotI64
  val rem = Primitive.remI64
  val abs : i64 -> i64 = abs
  val ~ : i64 -> i64 = ~
  type int = i64
end

structure U8 = struct
  val wordSize = 8
  fun compare (x : u8, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u8, y) = if y < x then y else x
  fun max (x : u8, y) = if x < y then y else x
  val toInt = Primitive.u8ToI32
  val fromInt = Primitive.i32ToU8
  val toI8 = Primitive.u8ToI8Option
  val toI16 = Primitive.u8ToI16Option
  val toI32 = Primitive.u8ToI32Option
  val toI64 = Primitive.u8ToI64Option
  val toU16 = Primitive.u8ToU16Option
  val toU32 = Primitive.u8ToU32Option
  val toU64 = Primitive.u8ToU64Option
  val toLarge = Primitive.u8ToU64
  val truncate = Primitive.u64ToU8Truncate
  val andb = Primitive.andbU8
  val orb = Primitive.orbU8
  val xorb = Primitive.xorbU8
  val notb = Primitive.notbU8
  val shiftLeft = Primitive.shiftLeftU8
  val shiftRight = Primitive.shiftRightU8
  val shiftRightArithmetic = Primitive.shiftRightArithmeticU8
  val ~ : u8 -> u8 = ~
  type word = u8
end

structure U16 = struct
  val wordSize = 16
  fun compare (x : u16, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u16, y) = if y < x then y else x
  fun max (x : u16, y) = if x < y then y else x
  val toInt = Primitive.u16ToI32
  val fromInt = Primitive.i32ToU16
  val toI8 = Primitive.u16ToI8Option
  val toI16 = Primitive.u16ToI16Option
  val toI32 = Primitive.u16ToI32Option
  val toI64 = Primitive.u16ToI64Option
  val toU8 = Primitive.u16ToU8Option
  val toU32 = Primitive.u16ToU32Option
  val toU64 = Primitive.u16ToU64Option
  val toLarge = Primitive.u16ToU64
  val truncate = Primitive.u64ToU16Truncate
  val andb = Primitive.andbU16
  val orb = Primitive.orbU16
  val xorb = Primitive.xorbU16
  val notb = Primitive.notbU16
  val shiftLeft = Primitive.shiftLeftU16
  val shiftRight = Primitive.shiftRightU16
  val shiftRightArithmetic = Primitive.shiftRightArithmeticU16
  val ~ : u16 -> u16 = ~
  type word = u16
end

structure U32 = struct
  val wordSize = 32
  fun compare (x : u32, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u32, y) = if y < x then y else x
  fun max (x : u32, y) = if x < y then y else x
  val toInt = Primitive.u32ToI32
  val fromInt = Primitive.i32ToU32
  val toI8 = Primitive.u32ToI8Option
  val toI16 = Primitive.u32ToI16Option
  val toI32 = Primitive.u32ToI32Option
  val toI64 = Primitive.u32ToI64Option
  val toU8 = Primitive.u32ToU8Option
  val toU16 = Primitive.u32ToU16Option
  val toU64 = Primitive.u32ToU64Option
  val toLarge = Primitive.u32ToU64
  val truncate = Primitive.u64ToU32Truncate
  val andb = Primitive.andbU32
  val orb = Primitive.orbU32
  val xorb = Primitive.xorbU32
  val notb = Primitive.notbU32
  val shiftLeft = Primitive.shiftLeftU32
  val shiftRight = Primitive.shiftRightU32
  val shiftRightArithmetic = Primitive.shiftRightArithmeticU32
  val ~ : u32 -> u32 = ~
  type word = u32
end

structure U64 = struct
  val wordSize = 64
  fun compare (x : u64, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u64, y) = if y < x then y else x
  fun max (x : u64, y) = if x < y then y else x
  val toInt = Primitive.u64ToI32
  val fromInt = Primitive.i32ToU64
  val toI8 = Primitive.u64ToI8Option
  val toI16 = Primitive.u64ToI16Option
  val toI32 = Primitive.u64ToI32Option
  val toI64 = Primitive.u64ToI64Option
  val toU8 = Primitive.u64ToU8Option
  val toU16 = Primitive.u64ToU16Option
  val toU32 = Primitive.u64ToU32Option
  fun toLarge (x : u64) = x
  fun truncate (x : u64) = x
  val andb = Primitive.andbU64
  val orb = Primitive.orbU64
  val xorb = Primitive.xorbU64
  val notb = Primitive.notbU64
  val shiftLeft = Primitive.shiftLeftU64
  val shiftRight = Primitive.shiftRightU64
  val shiftRightArithmetic = Primitive.shiftRightArithmeticU64
  val ~ : u64 -> u64 = ~
  type word = u64
end
