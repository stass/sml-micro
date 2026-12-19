(* Float_arithmetic: the float operations on bit patterns.

   An arithmetic step computes in OCaml's binary64 arithmetic, gives
   [canonical_nan] for any NaN result, and rounds once into its format.  The
   operands are read into OCaml floats exactly: binary64 holds every binary32
   number.  A [real] result is the binary64 operation's own, correctly rounded
   once.  An [f32] result is the binary64 result rounded once more, to
   binary32; that gives the correctly rounded binary32 result of an addition,
   subtraction, multiplication or division of binary32 operands, because
   binary64 has at least 2p + 2 bits for binary32's precision p = 24 [L5].
   The rounding to binary32 is [Int32.bits_of_float], which is C's conversion
   from double to float [L15]; widening back is [Int32.float_of_bits], exact.
   So every result rests on the host's floating-point unit in the environment
   a process starts with: rounding to nearest with ties to even, subnormals
   kept.  No part of the compiler changes that environment, and the tests
   check it on each host that runs them: ties and subnormal results among the
   vectors worked out by hand, and both formats against an exact-rational
   oracle.  Each step is one OCaml float operation whose result is read back
   to a pattern, so no multiplication feeds an addition that a native code
   generator could fuse.  A conversion between the formats is the same reading
   and rounding with no operation between: exact to binary64, rounded once to
   binary32, where C's conversion gives the infinity IEEE 754 does when the
   rounded value overflows [L15].

   A NaN result, from a NaN operand or an invalid operation, becomes the
   canonical NaN before its pattern is read, so the host's choice of NaN
   pattern never shows.  The sign operations never go through an OCaml
   float: reading a signaling NaN into one and back could quiet it.

   Every operation takes the format typing gave it and checks each
   operand's pattern against it, so a typing or elaboration mistake that
   hands it a pattern of the other format stops with an internal error
   rather than giving a result of the wrong format. *)

let sign_bit format = Int64.shift_left 1L (Float_pattern.width format - 1)

(* spec/isa states a real's canonical NaN by its high word, its low word
   0, so that every constant of the table is a word. *)
let canonical_nan : Float_pattern.format -> Float_pattern.t = function
  | F32 -> Float_pattern.of_bits F32 (Int64.of_int Isa.canonical_nan_f32)
  | F64 ->
      Float_pattern.of_bits
        F64
        (Int64.shift_left (Int64.of_int Isa.canonical_nan_real_high) 32)

(* The bits of [pattern], which must be of [format]. *)
let bits_at format pattern =
  if Float_pattern.format pattern <> format then
    Internal_error.unlocated "Float_arithmetic: an operand of the other format";
  Float_pattern.bits pattern

(* The number a pattern of [format] holds, exactly; a NaN for every NaN
   pattern. *)
let to_float (format : Float_pattern.format) pattern =
  let bits = bits_at format pattern in
  match format with
  | F64 -> Int64.float_of_bits bits
  | F32 -> Int32.float_of_bits (Int64.to_int32 bits)

(* [x] rounded once into [format], a NaN made canonical. *)
let of_float (format : Float_pattern.format) x =
  if Float.is_nan x then canonical_nan format
  else
    match format with
    | F64 -> Float_pattern.of_bits F64 (Int64.bits_of_float x)
    | F32 -> Float_pattern.of_bits F32 (Int64.of_int32 (Int32.bits_of_float x))

let arithmetic format (operation : Infix.arithmetic) a b =
  let x = to_float format a and y = to_float format b in
  let result =
    match operation with
    | Add -> x +. y
    | Subtract -> x -. y
    | Multiply -> x *. y
    | Float_divide -> x /. y
    | Floor_divide | Floor_modulo ->
        Internal_error.unlocated "Float_arithmetic: `div` or `mod` on a float"
  in
  of_float format result

let negate format a =
  Float_pattern.of_bits format
    (Int64.logxor (bits_at format a) (sign_bit format))

let absolute format a =
  Float_pattern.of_bits format
    (Int64.logand (bits_at format a) (Int64.lognot (sign_bit format)))

(* OCaml's ordering of two floats is IEEE 754's: false when either is a
   NaN, and [-0.0] equal to [0.0].  [x] and [y] are of type [float], so
   each operator is the float comparison. *)
let holds format (ordering : Infix.ordering) a b =
  let (x : float) = to_float format a and (y : float) = to_float format b in
  match ordering with
  | Less_than -> x < y
  | Greater_than -> x > y
  | Less_or_equal -> x <= y
  | Greater_or_equal -> x >= y

(* OCaml's [=] on two values of type [float] is IEEE 754's equality, as
   its orderings are; [Float.equal] is not, since it makes a NaN equal to
   itself. *)
let equal format a b =
  let (x : float) = to_float format a and (y : float) = to_float format b in
  x = y

(* [to_float] reads the operand exactly; [of_float] rounds it once into
   [into] (header) and makes a NaN canonical. *)
let convert ~from ~into a = of_float into (to_float from a)
