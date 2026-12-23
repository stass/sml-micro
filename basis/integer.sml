(* The integer structures: `Int` (also `I32`), `I8`, `I16` and `I64`
   after SML's INTEGER signature, `U8` to `U64` after its WORD
   signature.  The arithmetic and ordering themselves are the
   overloaded operators, which no structure names again.  Each
   structure declares its type last, so `int` in its body is still the
   initial `int`.

   The native operations are primitives, bound by name: by the
   conversion naming rule, `toInt` and `fromInt` fault with `Overflow`
   when the value does not fit, and `toU16` and its siblings return
   `option`.  `quot` and `rem` are the signed structures', the bit
   operations and the named shifts (`shiftLeft`, `shiftRight`,
   `shiftRightArithmetic`, by a `word` count, total) the unsigned ones',
   as in SML.  `~` and `abs` are the overloaded initial names, each
   bound at the structure's type, so the binding is the primitive
   itself; a `val` is not recursive, so `abs` on its right is the
   initial one.

   The large type is `i64` in a signed structure and `u64` in an unsigned
   one: `toLarge` widens to it, a signed `fromLarge` converts back and
   faults as `fromInt` does, and `truncate` keeps the low bits of it.
   An unsigned structure has no `fromLarge`, since SML's keeps the low
   bits.  In `I64` and `U64` they are the identity.

   A signed structure's `toBits` gives its value's two's-complement
   pattern as the unsigned type of its width, and `fromBits` reads such a
   pattern back with the sign.  Each is the conversion that keeps the low
   bits, as `truncate` is, between types of one width, so it keeps every
   bit and never faults; an unsigned `fromInt` faults on a negative
   value.

   `toString` and `fromString` are SML's: decimal with `~` for a sign in a
   signed structure, hexadecimal in an unsigned one, written in capitals
   and without a prefix.  `fromString` skips white space, reads what it can
   and ignores what follows; it gives `NONE` where no digit is, and faults
   with `Overflow`, as SML raises it, on a number outside the type.

   Left out: `fmt` and `scan`.  The structures repeat one text per type (tracker
   basis_integer_structures_repeat). *)

local
  (* A text of up to 24 characters as three integers hold it, eight
     characters each, the last in the low byte of `low`. *)
  fun text (count, high, middle, low) =
    Primitive.stringOfBytes (Primitive.bytesFromWords (count, high, middle, low))

  fun placed (word, code : u32, shift) =
    Primitive.orbU64 (word, Primitive.shiftLeftU64 (Primitive.u32ToU64 code, shift))

  (* The characters of the digits of `m` in `base`, the last at bit `shift`
     of `word` and each earlier one eight bits higher, with zeros before
     them up to bit `least`; and the bit above the first. *)
  fun digits (m : u32, base : u32, word : u64, shift : u32, least : u32) =
    let
      val rest = m div base
      val digit = m - rest * base
      val code = if digit < 0w10 then digit + 0w48 else digit + 0w55
      val word = placed (word, code, shift)
      val above = shift + 0w8
    in
      if rest = 0w0 andalso above >= least then (word, above)
      else digits (rest, base, word, above, least)
    end

  fun eightDigits (m, base) =
    let val (word, _) = digits (m, base, 0w0, 0w0, 0w64) in word end

  fun characters shift =
    Primitive.u32ToI32Truncate (Primitive.shiftRightU32 (shift, 0w3))

  (* `leading` in decimal, under a sign where `negative`, before the `below`
     digits, 0, 8 or 16, that `middle` and `low` hold.  A sign above eight
     digits stands in the next integer, for which there is room: `leading`
     has at most three digits where 16 are below. *)
  fun decimal (negative, leading, below, middle, low) =
    let
      val (word, above) = digits (leading, 0w10, 0w0, 0w0, 0w0)
      val (sign, word, above) =
        if not negative then (0w0, word, above)
        else if above = 0w64 then (0w126, word, 0w72)
        else (0w0, placed (word, 0w126, above), above + 0w8)
      val count = characters above + below
    in
      case below of
        0 => text (count, 0w0, sign, word)
      | 8 => text (count, sign, word, low)
      | _ => text (count, word, middle, low)
    end

  fun decimal32 (x : i32) =
    let
      val negative = x < 0
      val bits = Primitive.i32ToU32Truncate x
      val m = if negative then 0w0 - bits else bits
    in
      if m < 0w100000000 then decimal (negative, m, 0, 0w0, 0w0)
      else
        decimal
          (negative, m div 0w100000000, 8, 0w0, eightDigits (m mod 0w100000000, 0w10))
    end

  fun decimal64 (x : i64) =
    let
      val negative = x < 0
      val bits = Primitive.i64ToU64Truncate x
      val m = if negative then 0w0 - bits else bits
      val rest = m div 0w100000000
      fun part m = Primitive.u64ToU32Truncate m
      fun low () = eightDigits (part (m mod 0w100000000), 0w10)
    in
      if rest = 0w0 then decimal (negative, part m, 0, 0w0, 0w0)
      else if rest < 0w100000000 then decimal (negative, part rest, 8, 0w0, low ())
      else
        decimal
          (negative, part (rest div 0w100000000), 16,
           eightDigits (part (rest mod 0w100000000), 0w10), low ())
    end

  fun hexadecimal32 m =
    let
      val (word, above) = digits (m, 0w16, 0w0, 0w0, 0w0)
    in
      text (characters above, 0w0, 0w0, word)
    end

  fun hexadecimal64 (m : u64) =
    let
      val high = Primitive.u64ToU32Truncate (Primitive.shiftRightU64 (m, 0w32))
      val low = Primitive.u64ToU32Truncate m
    in
      if high = 0w0 then hexadecimal32 low
      else
        let
          val (word, above) = digits (high, 0w16, 0w0, 0w0, 0w0)
        in
          text (8 + characters above, 0w0, word, eightDigits (low, 0w16))
        end
    end

  (* The byte of `b` at `i`, or 0, no part of a number, at its end. *)
  fun byteAt (b, i) =
    if i < Primitive.bytesLength b then Primitive.bytesReadU8 (b, i) else 0w0

  fun afterSpaces (b, i) =
    let
      val byte = byteAt (b, i)
    in
      if byte = 0w32 orelse (0w9 <= byte andalso byte <= 0w13) then afterSpaces (b, i + 1)
      else i
    end

  fun isDigit (byte : u8) = 0w48 <= byte andalso byte <= 0w57

  (* The number that begins `s`, in decimal, a digit at a time below zero,
     where the least number lies too. *)
  fun decimalOf s =
    let
      val b = Primitive.stringToBytes s
      val start = afterSpaces (b, 0)
      val sign = byteAt (b, start)
      val negative = sign = 0w126 orelse sign = 0w45
      val first = if negative orelse sign = 0w43 then start + 1 else start
      fun from (i, below : i64) =
        let
          val byte = byteAt (b, i)
        in
          if isDigit byte then
            from (i + 1, below * 10 - Primitive.u8ToI64 (byte - 0w48))
          else if negative then below
          else ~ below
        end
    in
      if isDigit (byteAt (b, first)) then SOME (from (first, 0)) else NONE
    end

  (* The value of a hexadecimal digit, or 16. *)
  fun hexadecimalDigit byte =
    let
      val letter = Primitive.orbU8 (byte, 0wx20)
    in
      if isDigit byte then byte - 0w48
      else if 0w97 <= letter andalso letter <= 0w102 then letter - 0w87
      else 0w16
    end

  (* The number that begins `s`, in hexadecimal, after `0x` or `0wx` where a
     digit follows it. *)
  fun hexadecimalOf s =
    let
      val b = Primitive.stringToBytes s
      fun digitAt i = hexadecimalDigit (byteAt (b, i))
      fun isX i = Primitive.orbU8 (byteAt (b, i), 0wx20) = 0w120
      val start = afterSpaces (b, 0)
      val first =
        if byteAt (b, start) <> 0w48 then start
        else if isX (start + 1) andalso digitAt (start + 2) < 0w16 then start + 2
        else if byteAt (b, start + 1) = 0w119 andalso isX (start + 2)
                andalso digitAt (start + 3) < 0w16 then start + 3
        else start
      fun from (i, m : u64) =
        let
          val digit = digitAt i
        in
          if digit = 0w16 then m
          else if m >= 0wx1000000000000000 then Primitive.overflowFault ()
          else from (i + 1, m * 0w16 + Primitive.u8ToU64 digit)
        end
    in
      if digitAt first < 0w16 then SOME (from (first, 0w0)) else NONE
    end
in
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
  fun toString x = decimal32 x
  fun fromString s = Option.map Primitive.i64ToI32 (decimalOf s)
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
  fun toString x = decimal32 (Primitive.i8ToI32 x)
  fun fromString s = Option.map Primitive.i64ToI8 (decimalOf s)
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
  fun toString x = decimal32 (Primitive.i16ToI32 x)
  fun fromString s = Option.map Primitive.i64ToI16 (decimalOf s)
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
  fun toString x = decimal64 x
  fun fromString s = decimalOf s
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
  fun toString x = hexadecimal32 (Primitive.u8ToU32 x)
  fun fromString s = Option.map Primitive.u64ToU8 (hexadecimalOf s)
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
  fun toString x = hexadecimal32 (Primitive.u16ToU32 x)
  fun fromString s = Option.map Primitive.u64ToU16 (hexadecimalOf s)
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
  fun toString x = hexadecimal32 x
  fun fromString s = Option.map Primitive.u64ToU32 (hexadecimalOf s)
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
  fun toString x = hexadecimal64 x
  fun fromString s = hexadecimalOf s
  type word = u64
end
end
