(* Tests of Float_arithmetic, the float operations on bit patterns (design
   4, "Floating point"; design 9, "Floating point").

   - Vectors: each operation at its hard cases, the expected patterns
     worked out by hand from the formats [L14] and written here as hex,
     apart from the module: ties to even, subnormal results kept,
     overflow to an infinity, underflow to zero, signed zeros, NaN
     results made canonical whatever the operands' NaNs, the sign
     operations keeping a NaN's payload, and ordering with NaNs and
     zeros.
   - Oracle: random finite operands of each format, each result checked
     against the exact rational result rounded to nearest with ties to
     even by a search over the patterns written here, with Exact.  For
     [f32] this checks the double rounding the module rests on [L5]; for
     [real], the host's binary64 arithmetic. *)

let pattern format bits = Float_pattern.of_bits format bits

let hex p =
  match Float_pattern.format p with
  | F64 -> Printf.sprintf "%016LX" (Float_pattern.bits p)
  | F32 -> Printf.sprintf "%08LX" (Float_pattern.bits p)

let symbol : Infix.arithmetic -> string = function
  | Add -> "+"
  | Subtract -> "-"
  | Multiply -> "*"
  | Float_divide -> "/"
  | Floor_divide -> "div"
  | Floor_modulo -> "mod"

(* [(operation, a, b, expected)], every pattern of [format]. *)
let arithmetic_case format (operation, a, b, expected) =
  let a = pattern format a and b = pattern format b in
  let name = Printf.sprintf "%s %s %s" (hex a) (symbol operation) (hex b) in
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check string)
        name
        (hex (pattern format expected))
        (hex (Float_arithmetic.arithmetic format operation a b)))

(* binary64: 1.0 3FF0000000000000, 2.0 4000000000000000, 0.5
   3FE0000000000000, 0.75 3FE8000000000000, ~1.0 BFF0000000000000, 2^-53
   3CA0000000000000, the largest finite 7FEFFFFFFFFFFFFF, the least
   normal 0010000000000000, the least subnormal 0000000000000001. *)
let real_vectors =
  [ (Infix.Add, 0x3FF0000000000000L, 0x4000000000000000L, 0x4008000000000000L);
    (* 0.1 + 0.2: 1999999999999A * 2^-56 + 1999999999999A * 2^-55 =
       4CCCCCCCCCCCCE * 2^-56, two bits too many; 4CCCCCCCCCCCCE / 4 =
       13333333333333.8, a tie, to the even 13333333333334. *)
    (Add, 0x3FB999999999999AL, 0x3FC999999999999AL, 0x3FD3333333333334L);
    (* 1 + 2^-53 is the midpoint of 1 and 1 + 2^-52: to even, 1. *)
    (Add, 0x3FF0000000000000L, 0x3CA0000000000000L, 0x3FF0000000000000L);
    (* (1 + 2^-52) + 2^-53, midway between odd ...01 and even ...02. *)
    (Add, 0x3FF0000000000001L, 0x3CA0000000000000L, 0x3FF0000000000002L);
    (* A subnormal difference, kept: 2^-1074. *)
    (Subtract, 0x0010000000000001L, 0x0010000000000000L, 0x0000000000000001L);
    (* 2^-1075, half the least subnormal: a tie, to the even zero. *)
    (Multiply, 0x0000000000000001L, 0x3FE0000000000000L, 0x0000000000000000L);
    (* 0.75 * 2^-1074 is nearer the least subnormal. *)
    (Multiply, 0x0000000000000001L, 0x3FE8000000000000L, 0x0000000000000001L);
    (* Underflow keeps the sign: -2^-1075 rounds to negative zero. *)
    (Multiply, 0x8000000000000001L, 0x3FE0000000000000L, 0x8000000000000000L);
    (Add, 0x7FEFFFFFFFFFFFFFL, 0x7FEFFFFFFFFFFFFFL, 0x7FF0000000000000L);
    (Multiply, 0xFFEFFFFFFFFFFFFFL, 0x4000000000000000L, 0xFFF0000000000000L);
    (* The largest finite plus half its unit in the last place, 2^970
       (7C90000000000000): a tie, to the even significand 2^53, which is
       2^1024, an infinity. *)
    (Add, 0x7FEFFFFFFFFFFFFFL, 0x7C90000000000000L, 0x7FF0000000000000L);
    (* Plus a quarter of it, 2^969 (7C80000000000000): back to the largest. *)
    (Add, 0x7FEFFFFFFFFFFFFFL, 0x7C80000000000000L, 0x7FEFFFFFFFFFFFFFL);
    ( Float_divide,
      0x3FF0000000000000L,
      0x0000000000000000L,
      0x7FF0000000000000L );
    ( Float_divide,
      0x3FF0000000000000L,
      0x8000000000000000L,
      0xFFF0000000000000L );
    (* Signed zeros. *)
    (Add, 0x8000000000000000L, 0x0000000000000000L, 0x0000000000000000L);
    (Add, 0x8000000000000000L, 0x8000000000000000L, 0x8000000000000000L);
    (Subtract, 0x8000000000000000L, 0x0000000000000000L, 0x8000000000000000L);
    (Multiply, 0x0000000000000000L, 0xBFF0000000000000L, 0x8000000000000000L);
    (Subtract, 0x3FF8000000000000L, 0x3FF8000000000000L, 0x0000000000000000L);
    (* Invalid operations and NaN operands: the canonical NaN, positive,
       whatever the host makes (x86-64 makes FFF8000000000000 for 0/0) and
       whatever the operand's sign or payload. *)
    ( Float_divide,
      0x0000000000000000L,
      0x0000000000000000L,
      0x7FF8000000000000L );
    (Subtract, 0x7FF0000000000000L, 0x7FF0000000000000L, 0x7FF8000000000000L);
    (Multiply, 0x7FF0000000000000L, 0x8000000000000000L, 0x7FF8000000000000L);
    (Add, 0x7FF0000000000001L, 0x3FF0000000000000L, 0x7FF8000000000000L);
    (Add, 0x3FF0000000000000L, 0xFFF8000000000000L, 0x7FF8000000000000L);
    (Multiply, 0x7FF800000000ABCDL, 0x3FF0000000000000L, 0x7FF8000000000000L) ]

(* binary32: 1.0 3F800000, 2.0 40000000, 0.5 3F000000, 0.75 3F400000,
   ~1.0 BF800000, 2^-24 33800000, the largest finite 7F7FFFFF, the least
   normal 00800000, the least subnormal 00000001. *)
let f32_vectors =
  [ (Infix.Add, 0x3F800000L, 0x40000000L, 0x40400000L);
    (* 0.1 + 0.2: CCCCCD * 2^-27 + CCCCCD * 2^-26 = 2666667 * 2^-27, two
       bits too many; 2666667 / 4 = 999999.C, up to 99999A at 2^-25. *)
    (Add, 0x3DCCCCCDL, 0x3E4CCCCDL, 0x3E99999AL);
    (Add, 0x3F800000L, 0x33800000L, 0x3F800000L);
    (Add, 0x3F800001L, 0x33800000L, 0x3F800002L);
    (Subtract, 0x00800001L, 0x00800000L, 0x00000001L);
    (Multiply, 0x00000001L, 0x3F000000L, 0x00000000L);
    (Multiply, 0x00000001L, 0x3F400000L, 0x00000001L);
    (Multiply, 0x80000001L, 0x3F000000L, 0x80000000L);
    (Multiply, 0x7F7FFFFFL, 0x40000000L, 0x7F800000L);
    (* The largest finite plus 2^103 (73000000), half its unit in the last
       place: a tie, to the even significand, an infinity; plus 2^102
       (72800000): the largest.  binary64 holds both sums exactly, so the
       one rounding to binary32 decides. *)
    (Add, 0x7F7FFFFFL, 0x73000000L, 0x7F800000L);
    (Add, 0x7F7FFFFFL, 0x72800000L, 0x7F7FFFFFL);
    (Add, 0x7F7FFFFFL, 0x3F800000L, 0x7F7FFFFFL);
    (Float_divide, 0x3F800000L, 0x80000000L, 0xFF800000L);
    (* 1 / 3: AAAAAA.AA... * 2^-25, up from AAAAAA to AAAAAB. *)
    (Float_divide, 0x3F800000L, 0x40400000L, 0x3EAAAAABL);
    (Add, 0x80000000L, 0x00000000L, 0x00000000L);
    (Multiply, 0x00000000L, 0xBF800000L, 0x80000000L);
    (Subtract, 0x3FC00000L, 0x3FC00000L, 0x00000000L);
    (Float_divide, 0x00000000L, 0x00000000L, 0x7FC00000L);
    (Subtract, 0xFF800000L, 0xFF800000L, 0x7FC00000L);
    (Add, 0x7F800001L, 0x3F800000L, 0x7FC00000L);
    (Multiply, 0xFFC00001L, 0x3F800000L, 0x7FC00000L) ]

let sign_case name operation format bits expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check string)
        name
        (hex (pattern format expected))
        (hex (operation format (pattern format bits))))

(* The sign operations act on the sign bit alone: a NaN keeps its payload
   and a signaling NaN stays signaling. *)
let sign_cases =
  let negate = Float_arithmetic.negate in
  let absolute = Float_arithmetic.absolute in
  [ sign_case "~0.0" negate F64 0x0000000000000000L 0x8000000000000000L;
    sign_case "~ of a signaling NaN" negate F64 0x7FF0000000000001L
      0xFFF0000000000001L;
    sign_case "abs of a negative NaN" absolute F64 0xFFF800000000ABCDL
      0x7FF800000000ABCDL;
    sign_case "~ of an f32 signaling NaN" negate F32 0x7F800001L 0xFF800001L;
    sign_case "abs of an f32 negative NaN" absolute F32 0xFFC00001L 0x7FC00001L;
    sign_case "abs ~0.0 in f32" absolute F32 0x80000000L 0x00000000L ]

let ordering_case format (ordering, a, b, expected) =
  let name =
    Printf.sprintf "%s %s %s"
      (hex (pattern format a))
      (match (ordering : Infix.ordering) with
      | Less_than -> "<"
      | Greater_than -> ">"
      | Less_or_equal -> "<="
      | Greater_or_equal -> ">=")
      (hex (pattern format b))
  in
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check bool)
        name
        expected
        (Float_arithmetic.holds format ordering (pattern format a)
           (pattern format b)))

let real_orderings =
  [ (Infix.Less_than, 0x7FF8000000000000L, 0x3FF0000000000000L, false);
    (Greater_or_equal, 0x7FF8000000000000L, 0x7FF8000000000000L, false);
    (Less_or_equal, 0x3FF0000000000000L, 0x7FF0000000000001L, false);
    (Greater_than, 0x3FF0000000000000L, 0xFFF8000000000000L, false);
    (Less_than, 0x8000000000000000L, 0x0000000000000000L, false);
    (Less_or_equal, 0x8000000000000000L, 0x0000000000000000L, true);
    (Greater_or_equal, 0x0000000000000000L, 0x8000000000000000L, true);
    (Less_than, 0xFFF0000000000000L, 0x8000000000000001L, true);
    (Greater_than, 0x0000000000000001L, 0x0000000000000000L, true);
    (Less_than, 0x7FEFFFFFFFFFFFFFL, 0x7FF0000000000000L, true) ]

let f32_orderings =
  [ (Infix.Less_than, 0x7FC00000L, 0x3F800000L, false);
    (Greater_than, 0x3F800000L, 0x7F800001L, false);
    (Less_than, 0x80000000L, 0x00000000L, false);
    (Greater_or_equal, 0x80000000L, 0x00000000L, true);
    (Less_than, 0x3F800000L, 0x3F800001L, true);
    (Greater_than, 0x00000001L, 0x80000001L, true) ]

(* The oracle.  A finite pattern, and the infinity, as [m * 2^k] by the
   formats' encoding [L14, Table D-2]: the infinity's encoding read the
   same way gives 2^(emax + 1), the value past the largest finite one
   that IEEE 754's rounding to nearest treats as the next float. *)
type format_facts = { precision : int; exponent_bits : int }

let facts : Float_pattern.format -> format_facts = function
  | F32 -> { precision = 24; exponent_bits = 8 }
  | F64 -> { precision = 53; exponent_bits = 11 }

let infinity_bits format =
  let { precision; exponent_bits } = facts format in
  Int64.shift_left (Int64.pred (Int64.shift_left 1L exponent_bits))
    (precision - 1)

let negative_bit format =
  Int64.shift_left 1L (Float_pattern.width format - 1)

(* The magnitude of a pattern below or at the infinity: [(m, k)]. *)
let magnitude format bits =
  let { precision; exponent_bits } = facts format in
  let bias = (1 lsl (exponent_bits - 1)) - 1 in
  let fraction_mask = Int64.pred (Int64.shift_left 1L (precision - 1)) in
  let field =
    Int64.to_int
      (Int64.logand
         (Int64.shift_right_logical bits (precision - 1))
         (Int64.pred (Int64.shift_left 1L exponent_bits)))
  in
  let fraction = Int64.logand bits fraction_mask in
  if field = 0 then
    (Exact.of_unsigned_int64 fraction, 1 - bias - (precision - 1))
  else
    ( Exact.of_unsigned_int64 (Int64.logor fraction (Int64.succ fraction_mask)),
      field - bias - (precision - 1) )

(* An exact number [n / d * 2^k], [d] positive. *)
type exact = { n : Exact.t; d : Exact.t; k : int }

let compare_exact x y =
  let left = Exact.multiply x.n y.d and right = Exact.multiply y.n x.d in
  if x.k >= y.k then Exact.compare (Exact.shift_left left (x.k - y.k)) right
  else Exact.compare left (Exact.shift_left right (y.k - x.k))

let one = Exact.of_int 1

let of_magnitude (m, k) = { n = m; d = one; k }

let signed format bits =
  let x = of_magnitude (magnitude format bits) in
  if Int64.equal (Int64.logand bits (negative_bit format)) 0L then x
  else { x with n = Exact.negate x.n }

(* The exact result of [operation] on two operands from [signed], whose
   [d] is 1, which [common] and [Multiply] rely on; [None] for a zero
   divisor. *)
let exact_result (operation : Infix.arithmetic) a b =
  let common x y =
    let k = Int.min x.k y.k in
    (Exact.shift_left x.n (x.k - k), Exact.shift_left y.n (y.k - k), k)
  in
  match operation with
  | Add ->
      let p, q, k = common a b in
      Some { n = Exact.add p q; d = one; k }
  | Subtract ->
      let p, q, k = common a b in
      Some { n = Exact.subtract p q; d = one; k }
  | Multiply -> Some { n = Exact.multiply a.n b.n; d = one; k = a.k + b.k }
  | Float_divide ->
      let sign = Exact.compare b.n Exact.zero in
      if sign = 0 then None
      else if sign > 0 then Some { n = a.n; d = b.n; k = a.k - b.k }
      else Some { n = Exact.negate a.n; d = Exact.negate b.n; k = a.k - b.k }
  | Floor_divide | Floor_modulo -> None

(* [x] rounded to nearest with ties to even: the largest pattern [lo] at
   or below [|x|] by a binary search over the ordered positive patterns,
   then [lo] or [lo + 1] by comparing [2 |x|] with their sum. *)
let round_exact format x =
  let negative = Exact.compare x.n Exact.zero < 0 in
  let size = if negative then { x with n = Exact.negate x.n } else x in
  let value bits = of_magnitude (magnitude format bits) in
  let top = infinity_bits format in
  let rec search low high =
    (* value low <= size < value high *)
    if Int64.equal (Int64.succ low) high then low
    else
      let middle = Int64.add low (Int64.div (Int64.sub high low) 2L) in
      if compare_exact (value middle) size <= 0 then search middle high
      else search low middle
  in
  let bits =
    if compare_exact (value top) size <= 0 then top
    else
      let lo = search 0L top in
      let hi = Int64.succ lo in
      let sum =
        let lo_m, lo_k = magnitude format lo in
        let hi_m, hi_k = magnitude format hi in
        let k = Int.min lo_k hi_k in
        { n =
            Exact.add
              (Exact.shift_left lo_m (lo_k - k))
              (Exact.shift_left hi_m (hi_k - k));
          d = one;
          k }
      in
      let against = compare_exact { size with k = size.k + 1 } sum in
      if against < 0 then lo
      else if against > 0 then hi
      else if Int64.equal (Int64.logand lo 1L) 0L then lo
      else hi
  in
  if negative then Int64.logor bits (negative_bit format) else bits

(* A finite pattern: an exponent field anywhere below the infinity's, or
   near [near]'s so that additions cancel and carry.  The first operand
   is drawn near 0, so about a quarter of them are zeros or subnormals. *)
let finite_gen format ~near =
  let open QCheck2.Gen in
  let { precision; exponent_bits } = facts format in
  let top_field = (1 lsl exponent_bits) - 2 in
  let near_field =
    Int64.to_int (Int64.shift_right_logical near (precision - 1))
    land ((1 lsl exponent_bits) - 1)
  in
  let+ field =
    oneof
      [ int_range 0 top_field;
        map
          (fun offset -> Int.max 0 (Int.min top_field (near_field + offset)))
          (int_range (-(precision + 2)) (precision + 2)) ]
  and+ fraction = int64
  and+ negative = bool in
  let fraction =
    Int64.logand fraction (Int64.pred (Int64.shift_left 1L (precision - 1)))
  in
  let bits =
    Int64.logor (Int64.shift_left (Int64.of_int field) (precision - 1)) fraction
  in
  if negative then Int64.logor bits (negative_bit format) else bits

let operands_gen format =
  let open QCheck2.Gen in
  let* operation =
    oneof_list [ Infix.Add; Subtract; Multiply; Float_divide ]
  in
  let* a = finite_gen format ~near:0L in
  let+ b = finite_gen format ~near:a in
  (operation, a, b)

let correctly_rounded format (operation, a, b) =
  match exact_result operation (signed format a) (signed format b) with
  | None -> true (* a zero divisor: the vectors' business *)
  | Some x ->
      let got =
        Float_pattern.bits
          (Float_arithmetic.arithmetic format operation (pattern format a)
             (pattern format b))
      in
      if Exact.equal x.n Exact.zero then
        (* An exact zero's sign is the vectors' business. *)
        Int64.equal (Int64.logand got (Int64.lognot (negative_bit format))) 0L
      else Int64.equal got (round_exact format x)

let oracle name format count =
  QCheck2.Test.make ~name ~count
    ~print:(fun (operation, a, b) ->
      Printf.sprintf "%s %s %s"
        (hex (pattern format a))
        (symbol operation)
        (hex (pattern format b)))
    (operands_gen format)
    (correctly_rounded format)

(* The float vectors of spec/isa (design 9, "Floating point", test row
   "Float vectors"), which spec/isa's test and the runtime's steps also
   run: each line of spec/isa/float_vectors.txt, a mnemonic and three hex
   patterns, through the evaluator's operation of that mnemonic.  The
   evaluator has no square root (tracker float_square_root_name) and no
   rounding to an integral value (tracker float_integral_and_copy_sign),
   so their vectors are left to spec/isa and the runtime. *)
let isa_vectors_file = "../../spec/isa/float_vectors.txt"

let isa_vector_case line =
  let format, base =
    match String.split_on_char ' ' line with
    | mnemonic :: _ when String.ends_with ~suffix:"64" mnemonic ->
        (Float_pattern.F64, String.sub mnemonic 0 (String.length mnemonic - 2))
    | mnemonic :: _ -> (Float_pattern.F32, mnemonic)
    | [] -> Alcotest.failf "%s: an empty vector" isa_vectors_file
  in
  let bits text = pattern format (Int64.of_string ("0x" ^ text)) in
  let arithmetic operation a b expected =
    Some
      (Alcotest.test_case line `Quick (fun () ->
           Alcotest.(check string)
             line
             (hex (bits expected))
             (hex (Float_arithmetic.arithmetic format operation (bits a) (bits b)))))
  in
  let ordering holds a b expected =
    Some
      (Alcotest.test_case line `Quick (fun () ->
           Alcotest.(check bool) line (expected = "1") (holds (bits a) (bits b))))
  in
  match (base, List.tl (String.split_on_char ' ' line)) with
  | "FADD", [ a; b; r ] -> arithmetic Infix.Add a b r
  | "FSUB", [ a; b; r ] -> arithmetic Infix.Subtract a b r
  | "FMUL", [ a; b; r ] -> arithmetic Infix.Multiply a b r
  | "FDIV", [ a; b; r ] -> arithmetic Infix.Float_divide a b r
  | "FEQ", [ a; b; r ] -> ordering (Float_arithmetic.equal format) a b r
  | "FLT", [ a; b; r ] ->
      ordering (Float_arithmetic.holds format Infix.Less_than) a b r
  | "FLE", [ a; b; r ] ->
      ordering (Float_arithmetic.holds format Infix.Less_or_equal) a b r
  | "FSQRT", [ "-"; _; _ ] -> None
  | ("FRIM" | "FRIP" | "FRIZ" | "FRIN"), [ "-"; _; _ ] -> None
  | _ -> Alcotest.failf "%s: not a vector: %s" isa_vectors_file line

(* The exact integer an i64's bits hold. *)
let of_i64 bits =
  if Int64.compare bits 0L >= 0 then Exact.of_unsigned_int64 bits
  else Exact.negate (Exact.of_unsigned_int64 (Int64.neg bits))

(* The conversions into a float, each by the evaluator's operation for
   it (Eval's Float_convert and Integer_to_float): B's bits, read at the
   source's width, to A's pattern. *)
let isa_conversion : string -> (Int64.t -> Float_pattern.t) option =
  let of_i32 bits = of_i64 (Int64.of_int32 (Int64.to_int32 bits)) in
  function
  | "F2D" ->
      Some (fun b -> Float_arithmetic.convert ~from:F32 ~into:F64 (pattern F32 b))
  | "D2F" ->
      Some (fun b -> Float_arithmetic.convert ~from:F64 ~into:F32 (pattern F64 b))
  | "I2F" -> Some (fun b -> Float_rounding.of_integer F32 (of_i32 b))
  | "I2D" -> Some (fun b -> Float_rounding.of_integer F64 (of_i32 b))
  | "L2F" -> Some (fun b -> Float_rounding.of_integer F32 (of_i64 b))
  | "L2D" -> Some (fun b -> Float_rounding.of_integer F64 (of_i64 b))
  | "UL2F" ->
      Some (fun b -> Float_rounding.of_integer F32 (Exact.of_unsigned_int64 b))
  | "UL2D" ->
      Some (fun b -> Float_rounding.of_integer F64 (Exact.of_unsigned_int64 b))
  | _ -> None

(* The conversions to an integer, each by the evaluator's operation for it
   (Eval's Float_to_integer): the rounded value, or ["overflow"] where it
   is a NaN, an infinity or outside the type, which is where the evaluator
   faults; a value as its two's complement bits at the type's width. *)
let isa_to_integer : string -> (Int64.t -> string) option =
 fun mnemonic ->
  let rounding : Float_rounding.rounding option =
    match String.sub mnemonic 3 (String.length mnemonic - 3) with
    | "M" -> Some Floor
    | "P" -> Some Ceiling
    | "Z" -> Some Truncate
    | "N" -> Some Nearest
    | _ -> None
    | exception Invalid_argument _ -> None
  in
  let side =
    match String.sub mnemonic 0 3 with
    | "F2I" -> Some (Float_pattern.F32, Types.I32)
    | "D2I" -> Some (Float_pattern.F64, Types.I32)
    | "F2L" -> Some (Float_pattern.F32, Types.I64)
    | "D2L" -> Some (Float_pattern.F64, Types.I64)
    | _ -> None
    | exception Invalid_argument _ -> None
  in
  match (rounding, side) with
  | Some rounding, Some (format, into) ->
      Some
        (fun b ->
          match Float_rounding.to_integer rounding (pattern format b) with
          | Some n when Integer_arithmetic.fits into n ->
              let bits = Exact.low_bits n in
              if into = Types.I32 then
                Printf.sprintf "%08LX" (Int64.logand bits 0xFFFFFFFFL)
              else Printf.sprintf "%016LX" bits
          | Some _ | None -> "overflow")
  | _ -> None

let isa_to_integer_case line =
  match String.split_on_char ' ' line with
  | [ mnemonic; "-"; b; expected ] ->
      Option.map
        (fun convert ->
          Alcotest.test_case line `Quick (fun () ->
              Alcotest.(check string)
                line
                (String.uppercase_ascii expected)
                (String.uppercase_ascii (convert (Int64.of_string ("0x" ^ b))))))
        (isa_to_integer mnemonic)
  | _ -> None

let isa_conversion_case line =
  match String.split_on_char ' ' line with
  | [ mnemonic; "-"; b; expected ] ->
      Option.map
        (fun convert ->
          Alcotest.test_case line `Quick (fun () ->
              Alcotest.(check string)
                line
                (Printf.sprintf "%LX" (Int64.of_string ("0x" ^ expected)))
                (Printf.sprintf
                   "%LX"
                   (Float_pattern.bits (convert (Int64.of_string ("0x" ^ b)))))))
        (isa_conversion mnemonic)
  | _ -> None

let isa_vectors () =
  In_channel.with_open_text isa_vectors_file In_channel.input_all
  |> String.split_on_char '\n'
  |> List.map (fun line ->
         String.split_on_char ' ' line
         |> List.filter (( <> ) "")
         |> String.concat " ")
  |> List.filter (fun line -> line <> "" && line.[0] <> '#')
  |> List.filter_map (fun line ->
         match isa_conversion_case line with
         | Some case -> Some case
         | None -> (
             match isa_to_integer_case line with
             | Some case -> Some case
             | None -> isa_vector_case line))

let () =
  Alcotest.run
    "float arithmetic"
    [ ("spec/isa vectors", isa_vectors ());
      ("real", List.map (arithmetic_case F64) real_vectors);
      ("f32", List.map (arithmetic_case F32) f32_vectors);
      ("sign operations", sign_cases);
      ( "ordering",
        List.map (ordering_case F64) real_orderings
        @ List.map (ordering_case F32) f32_orderings );
      ( "oracle",
        List.map
          (fun test ->
            QCheck_alcotest.to_alcotest
              ~rand:(Random.State.make [| 411 |])
              test)
          [ oracle "f32 results are the exact results correctly rounded" F32
              20_000;
            oracle "real results are the exact results correctly rounded" F64
              5_000 ] ) ]
