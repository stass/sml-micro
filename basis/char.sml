(* Char: SML's CHAR signature over the 8-bit `char`, ordinals 0 to 255.
   The conversions to and from `u8` are primitives that compile to no
   instruction; everything else is built on them and on `U8`.  Where SML
   raises `Chr`, `chr` of a value outside 0 to 255 and `succ` and `pred`
   past the ends fault with `Overflow`, as `U8.fromInt` does.  The
   comparisons are the overloaded operators, which no structure names
   again.

   Left out: the escape-text functions (`toString`, `fromString`, `scan`
   and their C forms, `toCString` and the rest), which wait for the
   Basis's text functions. *)

structure Char = struct
  val toU8 = Primitive.charToU8
  val fromU8 = Primitive.u8ToChar

  val maxOrd = 255
  val minChar = fromU8 0w0
  val maxChar = fromU8 0wxFF

  fun ord c = U8.toInt (toU8 c)
  fun chr i = fromU8 (U8.fromInt i)
  fun succ c = chr (ord c + 1)
  fun pred c = chr (ord c - 1)

  fun compare (x : char, y) =
    if x < y then LESS else if y < x then GREATER else EQUAL

  fun isAscii c = ord c <= 127
  fun isUpper c = #"A" <= c andalso c <= #"Z"
  fun isLower c = #"a" <= c andalso c <= #"z"
  fun isDigit c = #"0" <= c andalso c <= #"9"
  fun isAlpha c = isUpper c orelse isLower c
  fun isAlphaNum c = isAlpha c orelse isDigit c
  fun isHexDigit c =
    isDigit c orelse (#"a" <= c andalso c <= #"f")
    orelse (#"A" <= c andalso c <= #"F")
  (* Space, tab, newline, vertical tab, form feed, carriage return. *)
  fun isSpace c = c = #" " orelse (#"\t" <= c andalso c <= #"\r")
  fun isGraph c = #"!" <= c andalso c <= #"~"
  fun isPrint c = isGraph c orelse c = #" "
  fun isPunct c = isGraph c andalso (if isAlphaNum c then false else true)
  fun isCntrl c = isAscii c andalso (if isPrint c then false else true)

  fun toUpper c = if isLower c then chr (ord c - 32) else c
  fun toLower c = if isUpper c then chr (ord c + 32) else c

  fun contains s c =
    let
      val b = Primitive.stringToBytes s
      val size = Primitive.bytesLength b
      val byte = toU8 c
      fun from i =
        i < size
        andalso (Primitive.bytesReadU8 (b, i) = byte orelse from (i + 1))
    in
      from 0
    end
  fun notContains s c = if contains s c then false else true

  type char = char
end

val ord = Char.ord
val chr = Char.chr
