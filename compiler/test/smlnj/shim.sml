(* The shim of the SML/NJ oracle: what SMLMicro adds to SML and the Basis relies
   on, written on SML/NJ's own Basis, so that basis/ loads into SML/NJ as
   written.  It loads first; Smlnj_oracle writes the structure Primitive after
   it, one value per named primitive of the compiler, from the helpers of Shim;
   oracle.sml follows, then the Basis.

   NJ keeps SML/NJ's own structures under one name before the Basis
   shadows List, Option, Int and the rest: the classification's adapted
   expressions name them there. *)

structure NJ = struct
  structure General = General
  structure Bool = Bool
  structure Option = Option
  structure List = List
  structure Array = Array
  structure Vector = Vector
  structure ListPair = ListPair
  structure Int = Int
  structure Int32 = Int32
  structure Int64 = Int64
  structure Word8 = Word8
  structure Word32 = Word32
  structure Word64 = Word64
  structure Char = Char
  structure Real = Real
  structure IEEEReal = IEEEReal
  structure StringCvt = StringCvt
  structure String = String
  structure Byte = Byte
  structure Word8Vector = Word8Vector
  structure Word8VectorSlice = Word8VectorSlice
end

(* The sized types.  SMLMicro's `int` is `i32`, one type, and the Basis
   uses both names for it, while SML/NJ reads an integer literal the
   Basis leaves to defaulting at its own 63-bit `int`: so `i32` is
   SML/NJ's `int`, and the primitives below check the 32-bit range
   themselves.  `i8`, `i16`, `u16` and `f32`, which SML/NJ lacks, are
   stand-ins of a type with literals of their kind, which only let the
   source load; every binding whose type holds one is excluded by the
   classification. *)
type i32 = int
type i64 = Int64.int
type u8 = Word8.word
type u32 = Word32.word
type u64 = Word64.word
type f64 = real
type i8 = Int32.int
type i16 = IntInf.int
type u16 = Word.word
type f32 = real

(* SMLMicro's initial `result`. *)
datatype ('a, 'e) result = Ok of 'a | Err of 'e

structure Shim = struct
  (* A faulting primitive raises Fault with the fault's name, as the
     fault table spells it; Oracle maps it to itself. *)
  exception Fault of string

  (* An integer type: its values as IntInf, its width and signedness. *)
  type 'a integer =
    { toLarge : 'a -> IntInf.int, fromLarge : IntInf.int -> 'a,
      bits : int, signed : bool }

  val i32 : i32 integer =
    { toLarge = Int.toLarge, fromLarge = Int.fromLarge, bits = 32,
      signed = true }
  val i64 : i64 integer =
    { toLarge = Int64.toLarge, fromLarge = Int64.fromLarge, bits = 64,
      signed = true }
  val u8 : u8 integer =
    { toLarge = Word8.toLargeInt, fromLarge = Word8.fromLargeInt, bits = 8,
      signed = false }
  val u32 : u32 integer =
    { toLarge = Word32.toLargeInt, fromLarge = Word32.fromLargeInt,
      bits = 32, signed = false }
  val u64 : u64 integer =
    { toLarge = Word64.toLargeInt, fromLarge = Word64.fromLargeInt,
      bits = 64, signed = false }
  val i8 : i8 integer =
    { toLarge = Int32.toLarge, fromLarge = Int32.fromLarge, bits = 8,
      signed = true }
  val i16 : i16 integer =
    { toLarge = fn n => n, fromLarge = fn n => n, bits = 16, signed = true }
  val u16 : u16 integer =
    { toLarge = Word.toLargeInt, fromLarge = Word.fromLargeInt, bits = 16,
      signed = false }

  fun power bits = IntInf.pow (2, bits)
  fun lowest ({ bits, signed, ... } : 'a integer) =
    if signed then ~ (power (bits - 1)) else 0
  fun highest ({ bits, signed, ... } : 'a integer) =
    if signed then power (bits - 1) - 1 else power bits - 1
  fun fits t n = lowest t <= n andalso n <= highest t

  (* The value of [n] in [t], or the fault Overflow. *)
  fun checked (t : 'a integer) n =
    if fits t n then #fromLarge t n else raise Fault "Overflow"

  (* The two's-complement pattern of [n] at [t]'s width, as a natural. *)
  fun pattern (t : 'a integer) n = IntInf.mod (n, power (#bits t))

  (* The value of [t] whose pattern is [p], read with [t]'s signedness. *)
  fun ofPattern (t : 'a integer) p =
    let val p = IntInf.mod (p, power (#bits t))
    in #fromLarge t (if p > highest t then p - power (#bits t) else p) end

  fun convert (from : 'a integer, into : 'b integer) x =
    checked into (#toLarge from x)
  fun convertOption (from : 'a integer, into : 'b integer) x =
    let val n = #toLarge from x
    in if fits into n then SOME (#fromLarge into n) else NONE end
  fun truncate (from : 'a integer, into : 'b integer) x =
    ofPattern into (#toLarge from x)

  fun quot (t : 'a integer) (x, y) =
    if #toLarge t y = 0 then raise Fault "DivideByZero"
    else checked t (IntInf.quot (#toLarge t x, #toLarge t y))
  fun rem (t : 'a integer) (x, y) =
    if #toLarge t y = 0 then raise Fault "DivideByZero"
    else #fromLarge t (IntInf.rem (#toLarge t x, #toLarge t y))

  fun bitwise operation (t : 'a integer) (x, y) =
    ofPattern t
      (operation (pattern t (#toLarge t x), pattern t (#toLarge t y)))
  fun complement (t : 'a integer) x =
    ofPattern t (IntInf.notb (pattern t (#toLarge t x)))

  (* Shifts are total: a count at or past the width gives 0, or the sign
     fill of an arithmetic right shift (Primitive.shift). *)
  fun count (t : 'a integer) (c : u32) =
    Word.fromInt (Int.min (Word32.toInt c, #bits t))
    handle Overflow => Word.fromInt (#bits t)
  fun shiftLeft (t : 'a integer) (x, c) =
    ofPattern t (IntInf.<< (pattern t (#toLarge t x), count t c))
  fun shiftRightLogical (t : 'a integer) (x, c) =
    ofPattern t (IntInf.~>> (pattern t (#toLarge t x), count t c))
  fun shiftRightArithmetic (t : 'a integer) (x, c) =
    let
      val p = pattern t (#toLarge t x)
      val signed = if p >= power (#bits t - 1) then p - power (#bits t) else p
    in
      ofPattern t (IntInf.~>> (signed, count t c))
    end

  fun charToU8 c = Word8.fromInt (Char.ord c)
  fun u8ToChar w = Char.chr (Word8.toInt w)

  (* A byte string is a Word8Vector. *)
  fun bytesRead (into : 'a integer) (b, i) =
    let
      val count = #bits into div 8
      fun from (n, read) =
        if n = count then #fromLarge into read
        else from (n + 1, read * 256 + Word8.toLargeInt (Word8Vector.sub (b, i + n)))
    in
      from (0, 0)
    end
    handle Subscript => raise Fault "Bounds" | Overflow => raise Fault "Bounds"
  fun bytesSlice (b, i, n) =
    Word8VectorSlice.vector (Word8VectorSlice.slice (b, i, SOME n))
    handle Subscript => raise Fault "Bounds"

  fun bytesConcatWith (b, l) =
    Byte.stringToBytes (String.concatWith (Byte.bytesToString b) (List.map Byte.bytesToString l))
  fun bytesFromWords (count, high, middle, low) =
    let
      fun byte (word, i) =
        Word8.fromLarge (Word64.toLarge (Word64.>> (word, Word.fromInt (56 - 8 * i))))
      fun bytes word = List.tabulate (8, fn i => byte (word, i))
      val all = Word8Vector.fromList (bytes high @ bytes middle @ bytes low)
    in
      bytesSlice (all, 24 - count, count)
    end

  fun boundsFault () = raise Fault "Bounds"
  fun overflowFault () = raise Fault "Overflow"
  fun objectTooLargeFault () = raise Fault "ObjectTooLarge"
  fun unreachableFault () = raise Fault "Unreachable"

  (* The operations only a builder's body reaches: SML/NJ runs its own
     builders in place of the bodies, so these only let the Basis load,
     and a run that reaches one is a defect of the oracle. *)
  fun bodyOnly _ = raise Fail "a body-only primitive applied"

  (* The allocations in a region: SML has no regions, so no program the
     oracle runs names one, and these only let the Basis load. *)
  fun regionOnly _ = raise Fail "a region primitive applied"

  (* The operations of the `bits` type, which SML lacks: no program the
     oracle runs names one, and these only let the Basis load.  A `bits`
     value stands as `()`. *)
  fun bitsOnly _ = raise Fail "a primitive of bits values applied"

  (* The operations on processes, which SML lacks, as the ones before. *)
  fun processOnly _ = raise Fail "a primitive of processes applied"

  (* binary64 through its big-endian bytes. *)
  fun f64ToBits r =
    Word8Vector.foldl
      (fn (b, w) => Word64.orb (Word64.<< (w, 0w8), Word64.fromLarge (Word8.toLarge b)))
      0w0 (PackReal64Big.toBytes r)
  fun f64FromBits w =
    PackReal64Big.fromBytes
      (Word8Vector.tabulate
         (8, fn i =>
            Word8.fromLarge (Word64.toLarge (Word64.>> (w, Word.fromInt (8 * (7 - i)))))))

  (* The integer [mode] rounds [r] to, in [into], or the fault Overflow
     for a NaN, an infinity or a value that does not fit. *)
  fun realToInteger mode (into : 'a integer) r =
    checked into (Real.toLargeInt mode r)
    handle Overflow => raise Fault "Overflow"
         | Domain => raise Fault "Overflow"
  fun integerToReal (from : 'a integer) x = Real.fromLargeInt (#toLarge from x)

end
