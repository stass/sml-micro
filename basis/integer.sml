(* The integer structures of design 4 ("Numbers"): `Int` (also `I32`),
   `I8`, `I16` and `I64` after SML's INTEGER signature, `U8` to `U64`
   after its WORD signature.  The arithmetic and ordering themselves are
   the overloaded operators, which no structure names again (design 4,
   "What each operator means").  Each structure declares its type last, so
   `int` in its body is still the initial `int`.

   Left out: the conversions, `quot`, `rem`, the bit operations and the
   shifts, native primitives, which Basis source has no way to bind
   (tracker basis_primitive_binding); `~` and `abs` (tracker
   negation_abs_domain); `toString`, `fromString`, `fmt` and `scan`, which
   need `String`.  The structures repeat one text per type (tracker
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
  type int = i64
end

structure U8 = struct
  val wordSize = 8
  fun compare (x : u8, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u8, y) = if y < x then y else x
  fun max (x : u8, y) = if x < y then y else x
  type word = u8
end

structure U16 = struct
  val wordSize = 16
  fun compare (x : u16, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u16, y) = if y < x then y else x
  fun max (x : u16, y) = if x < y then y else x
  type word = u16
end

structure U32 = struct
  val wordSize = 32
  fun compare (x : u32, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u32, y) = if y < x then y else x
  fun max (x : u32, y) = if x < y then y else x
  type word = u32
end

structure U64 = struct
  val wordSize = 64
  fun compare (x : u64, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL
  fun min (x : u64, y) = if y < x then y else x
  fun max (x : u64, y) = if x < y then y else x
  type word = u64
end
