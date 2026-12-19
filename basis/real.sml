(* The float structures of design 4 ("Floating point", "Basis"): `Real`
   (also `F64`) after SML's REAL signature, `F32` with the same members
   at `f32`, and `IEEEReal`, which holds the result type of `compareReal`
   alone.  `Real.Math` is the top-level `Math` (math.sml, which comes
   first), as SML's `Real` contains `Math`; `F32.Math` is its six
   functions at `f32`.  The arithmetic and ordering are the overloaded
   operators, which no structure names again; `~` and `abs` are bound at the
   structure's type, as in the integer structures.  Each structure
   declares its type last, so `real` in its body is still `f64`.

   The native operations are primitives (design 8, "Primitives"): `==`,
   which compares as IEEE 754 does; `toBits` and `fromBits`, which keep
   the whole pattern; and the conversions, each rounding once to nearest
   with ties to even into a float, or by its named rounding into an
   integer, faulting with `Overflow` on a NaN, an infinity or a value
   outside `int`.  The rest is SMLMicro code built on them (design 9,
   "Floating point").  The constants are written as their patterns, but
   the NaN, which is the canonical one any arithmetic step gives.

   `min` and `max` compare first and test for a NaN only when neither
   comparison holds, as MLton does: they return the other argument when
   exactly one is a NaN, as SML has it, the first when both are, and the
   first of two equal zeros.

   `compare` and `sign` are left out: each fails only on a NaN, and
   typing refuses a use with a diagnostic that names `compareReal`
   (design 4, "Where SML raises").  `F32.fromReal` rounds a `real` into
   `f32`, which SML's `fromLarge` does under a rounding mode.  Left out
   until their names are settled (tracker float_conversion_names): the
   conversions that take a rounding mode, return `option` or meet the
   other integer types.  Left out until a program needs them: SML's
   `realFloor` and its siblings, `class`, `isNormal`, `sameSign`,
   `copySign`, `nextAfter`, `split` and the conversions to and from
   text. *)

structure IEEEReal = struct
  datatype real_order = LESS | EQUAL | GREATER | UNORDERED
end

structure Real = struct
  val radix = 2
  val precision = 53
  val fromBits = Primitive.f64FromBits
  val toBits = Primitive.f64ToBits
  val posInf = fromBits 0wx7FF0000000000000
  val negInf = fromBits 0wxFFF0000000000000
  val nan = 0.0 / 0.0
  val maxFinite = fromBits 0wx7FEFFFFFFFFFFFFF
  val minPos = fromBits 0wx1
  val minNormalPos = fromBits 0wx10000000000000
  val == = Primitive.equalF64
  fun != (x, y) = not (== (x, y))
  fun isNan x = != (x, x)
  fun isFinite (x : real) = abs x < posInf
  fun signBit x = toBits x >= (0wx8000000000000000 : u64)
  fun compareReal (x : real, y) =
    if x < y then IEEEReal.LESS
    else if y < x then IEEEReal.GREATER
    else if == (x, y) then IEEEReal.EQUAL
    else IEEEReal.UNORDERED
  fun min (x, y) =
    if x <= y then x else if x > y then y else if isNan y then x else y
  fun max (x, y) =
    if x >= y then x else if x < y then y else if isNan y then x else y
  val fromInt = Primitive.i32ToF64
  val fromLargeInt = Primitive.i64ToF64
  fun toLarge (x : real) = x
  val floor = Primitive.f64ToI32Floor
  val ceil = Primitive.f64ToI32Ceil
  val trunc = Primitive.f64ToI32Trunc
  val round = Primitive.f64ToI32Round
  val abs : real -> real = abs
  val ~ : real -> real = ~
  structure Math = Math
  type real = real
end

structure F64 = Real

structure F32 = struct
  val radix = 2
  val precision = 24
  val fromBits = Primitive.f32FromBits
  val toBits = Primitive.f32ToBits
  val posInf = fromBits 0wx7F800000
  val negInf = fromBits 0wxFF800000
  val nan = (0.0 : f32) / 0.0
  val maxFinite = fromBits 0wx7F7FFFFF
  val minPos = fromBits 0wx1
  val minNormalPos = fromBits 0wx800000
  val == = Primitive.equalF32
  fun != (x, y) = not (== (x, y))
  fun isNan x = != (x, x)
  fun isFinite (x : f32) = abs x < posInf
  fun signBit x = toBits x >= 0wx80000000
  fun compareReal (x : f32, y) =
    if x < y then IEEEReal.LESS
    else if y < x then IEEEReal.GREATER
    else if == (x, y) then IEEEReal.EQUAL
    else IEEEReal.UNORDERED
  fun min (x, y) =
    if x <= y then x else if x > y then y else if isNan y then x else y
  fun max (x, y) =
    if x >= y then x else if x < y then y else if isNan y then x else y
  val fromInt = Primitive.i32ToF32
  val fromLargeInt = Primitive.i64ToF32
  val toLarge = Primitive.f32ToF64
  val fromReal = Primitive.f64ToF32
  val floor = Primitive.f32ToI32Floor
  val ceil = Primitive.f32ToI32Ceil
  val trunc = Primitive.f32ToI32Trunc
  val round = Primitive.f32ToI32Round
  val abs : f32 -> f32 = abs
  val ~ : f32 -> f32 = ~
  (* SML's MATH at `f32`: each function is `Math`'s at its arguments
     widened, which is exact, with the result rounded once to `f32`.  A
     `real` result within one `real` unit of the exact value rounds to
     within half an `f32` unit and 2^-29 more, so each meets the same
     bound as its `real` function; a NaN, an infinity, a zero and an
     exact `pow` stay exact through the rounding.  An infinity comes only
     from a `real` result past the largest `f32`, so an exact value
     within a `real` unit of that threshold may round to either side of
     it.  msun's own `f32` files are left out: its `powf` returns 0 or an
     infinity for some finite results of an exponent above 2^27.  The
     `Math` the bodies name is the top-level one: the inner structure is
     not bound until its `end`. *)
  structure Math = struct
    fun sin x = fromReal (Math.sin (toLarge x))
    fun cos x = fromReal (Math.cos (toLarge x))
    fun atan2 (y, x) = fromReal (Math.atan2 (toLarge y, toLarge x))
    fun exp x = fromReal (Math.exp (toLarge x))
    fun ln x = fromReal (Math.ln (toLarge x))
    fun pow (x, y) = fromReal (Math.pow (toLarge x, toLarge y))
  end
  type real = f32
end

(* SML's top-level conversions: `real` is `Real.fromInt`. *)
val real = Real.fromInt
val floor = Real.floor
val ceil = Real.ceil
val trunc = Real.trunc
val round = Real.round
