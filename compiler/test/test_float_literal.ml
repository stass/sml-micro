(* Tests of Float_literal, the compiler's own decimal conversion (design
   4, "Floating point"): vectors whose patterns were worked out by hand
   from the formats [L14], and properties checked through a decoder of
   patterns written here, apart from the conversion's encoder.

   - Vectors: exact values, the largest and least values of each format,
     halfway cases that round to even, f32 literals that round
     differently through binary64, the digits past the conversion's cut,
     and exponents too long for any integer.
   - Round trip: the exact decimal of every finite pattern, positive or
     negative, converts back to that pattern.
   - Midpoints: the exact midpoint between two neighboring floats rounds
     to the one whose significand is even, and the decimals just above
     and just below it to the nearer one.
   - binary64 only: random decimals agree with OCaml's [float_of_string],
     an independent conversion (the host C library's), used here as an
     oracle and nowhere in the compiler. *)

let hex format bits =
  match (format : Float_pattern.format) with
  | F64 -> Printf.sprintf "%016LX" bits
  | F32 -> Printf.sprintf "%08LX" bits

let show format = function
  | None -> "infinite"
  | Some bits -> hex format bits

let converted format text =
  Option.map Float_pattern.bits (Float_literal.round format text)

let check format text expected =
  Alcotest.(check string) text (show format expected)
    (show format (converted format text))

(* Patterns, decoded apart from the conversion's encoder: a finite
   pattern is (-1)^sign * m * 2^k. *)

type format_facts = { precision : int; exponent_bits : int }

let facts (format : Float_pattern.format) =
  match format with
  | F32 -> { precision = 24; exponent_bits = 8 }
  | F64 -> { precision = 53; exponent_bits = 11 }

let least_exponent facts =
  let emax = (1 lsl (facts.exponent_bits - 1)) - 1 in
  1 - emax - (facts.precision - 1)

let field_mask bits = Int64.sub (Int64.shift_left 1L bits) 1L

(* [Some (negative, m, k)] for a finite pattern, [None] for an infinity or
   a NaN. *)
let decode format bits =
  let facts = facts format in
  let fraction_bits = facts.precision - 1 in
  let fraction = Int64.logand bits (field_mask fraction_bits) in
  let field =
    Int64.to_int
      (Int64.logand
         (Int64.shift_right_logical bits fraction_bits)
         (field_mask facts.exponent_bits))
  in
  let negative =
    not
      (Int64.equal
         (Int64.shift_right_logical bits (Float_pattern.width format - 1))
         0L)
  in
  let least = least_exponent facts in
  if field = (1 lsl facts.exponent_bits) - 1 then None
  else if field = 0 then Some (negative, fraction, least)
  else
    Some
      ( negative,
        Int64.logor fraction (Int64.shift_left 1L fraction_bits),
        least + field - 1 )

(* A decimal as the test writes it: [digits * 10^scale], with its sign. *)
type decimal = { negative : bool; digits : Exact.t; scale : int }

let text { negative; digits; scale } =
  Printf.sprintf
    "%s%sE%s%d"
    (if negative then "~" else "")
    (Exact.to_string digits)
    (if scale < 0 then "~" else "")
    (abs scale)

let rec power base count =
  if count = 0 then Exact.of_int 1
  else Exact.multiply (Exact.of_int base) (power base (count - 1))

(* The exact decimal of [m * 2^k]: m * 2^k for k >= 0, else m * 5^-k over
   10^-k. *)
let exact_decimal ~negative m k =
  if k >= 0 then { negative; digits = Exact.shift_left m k; scale = 0 }
  else { negative; digits = Exact.multiply m (power 5 (-k)); scale = k }

(* [decimal] moved by [delta] units of its [places]th further digit: just
   above or just below it. *)
let nudged ?(places = 20) decimal delta =
  {
    decimal with
    digits =
      Exact.add
        (Exact.multiply decimal.digits (power 10 places))
        (Exact.of_int delta);
    scale = decimal.scale - places;
  }

let unsigned m = Exact.of_unsigned_int64 m


(* Vectors. *)

let f64_vectors =
  [
    ("1.0", Some 0x3FF0000000000000L);
    ("1.5", Some 0x3FF8000000000000L);
    ("~2.0", Some 0xC000000000000000L);
    ("0.0", Some 0L);
    ("~0.0", Some 0x8000000000000000L);
    ("0.000E5", Some 0L);
    ("1E0", Some 0x3FF0000000000000L);
    ("10E~1", Some 0x3FF0000000000000L);
    ("0.1", Some 0x3FB999999999999AL);
    ("1E23", Some 0x44B52D02C7E14AF6L);
    (* 2^53 + 1 and 2^53 + 3 lie halfway: each goes to the even one. *)
    ("9007199254740993.0", Some 0x4340000000000000L);
    ("9007199254740995.0", Some 0x4340000000000002L);
    (* The largest finite value, and the boundary to infinity at
       2^1024 - 2^970 = 1.797693134862315807...E308. *)
    ("1.7976931348623157E308", Some 0x7FEFFFFFFFFFFFFFL);
    ("1.7976931348623158E308", Some 0x7FEFFFFFFFFFFFFFL);
    ("1.7976931348623159E308", None);
    ("~1.7976931348623159E308", None);
    ("1E309", None);
    (* The least normal, the largest and the least subnormal; half the
       least subnormal is 2^-1075 = 2.4703282292062327208...E~324. *)
    ("2.2250738585072014E~308", Some 0x0010000000000000L);
    ("2.2250738585072009E~308", Some 0x000FFFFFFFFFFFFFL);
    ("4.9E~324", Some 1L);
    ("2.4703282292062328E~324", Some 1L);
    ("2.4703282292062327E~324", Some 0L);
    ("~2.4703282292062327E~324", Some 0x8000000000000000L);
    ("1E~400", Some 0L);
    (* Exponents past any integer saturate without changing the answer. *)
    ("1E99999999999999999999999999", None);
    ("1E~99999999999999999999999999", Some 0L);
    ("0.0E99999999999999999999999999", Some 0L);
  ]

let f32_vectors =
  [
    ("1.0", Some 0x3F800000L);
    ("1.5", Some 0x3FC00000L);
    ("~2.0", Some 0xC0000000L);
    ("~0.0", Some 0x80000000L);
    ("0.1", Some 0x3DCCCCCDL);
    (* 2^24 + 1 and 2^24 + 3 lie halfway. *)
    ("16777217.0", Some 0x4B800000L);
    ("16777219.0", Some 0x4B800002L);
    (* Just below the midpoint 1 + 1.5 * 2^-23 = 1.000000178813934326171875,
       which binary64 holds: through binary64 the literal would become
       that midpoint and then round to even, 3F800002. *)
    ("1.00000017881393432617187499", Some 0x3F800001L);
    ("1.000000178813934326171875", Some 0x3F800002L);
    (* The largest finite value, and the boundary to infinity at
       2^128 - 2^103 = 340282356779733661637539395458142568448, which
       binary64 holds too: just below it, the literal is the largest
       value, where through binary64 it would round to the boundary and
       then to infinity. *)
    ("3.4028235E38", Some 0x7F7FFFFFL);
    ("3.4028235677E38", Some 0x7F7FFFFFL);
    ("340282356779733661637539395458142568447.0", Some 0x7F7FFFFFL);
    ("340282356779733661637539395458142568448.0", None);
    ("3.4028235678E38", None);
    ("1E39", None);
    (* The least normal and the least subnormal, 2^-149 =
       1.40129846...E~45; half of it rounds to even, zero. *)
    ("1.17549435E~38", Some 0x00800000L);
    ("1.4E~45", Some 1L);
    ("7.006492321624085E~46", Some 0L);
    ("7.006492321624086E~46", Some 1L);
    ("1E~50", Some 0L);
  ]

(* The digits past the conversion's cut: the midpoint between 1 and
   1 + 2^-52 is a tie and rounds to 1, but any nonzero digit after it,
   however far, rounds it up. *)
let long_literals () =
  let midpoint = "1.00000000000000011102230246251565404236316680908203125" in
  let zeros count = String.make count '0' in
  check F64 midpoint (Some 0x3FF0000000000000L);
  check F64 (midpoint ^ zeros 2000) (Some 0x3FF0000000000000L);
  check F64 (midpoint ^ zeros 2000 ^ "1") (Some 0x3FF0000000000001L);
  check F64 (midpoint ^ zeros 2000 ^ "1E0") (Some 0x3FF0000000000001L);
  check F64 (zeros 3000 ^ "1.5" ^ zeros 3000) (Some 0x3FF8000000000000L)

(* Ties at the bottom of binary64: 2^-1075 rounds to zero, 3 * 2^-1075
   to 2 * 2^-1074, both even; each written out in all its digits. *)
let subnormal_ties () =
  let at m ~negative =
    text (exact_decimal ~negative (Exact.of_int m) (-1075))
  in
  check F64 (at 1 ~negative:false) (Some 0L);
  check F64 (at 3 ~negative:false) (Some 2L);
  check F64 (at 5 ~negative:true) (Some 0x8000000000000002L)

(* The midpoint with the most significant digits, 768: (2^54 - 1) *
   2^-1075, between 001FFFFFFFFFFFFF and 0020000000000000.  Moved 900
   digits up or down, the literal crosses the conversion's cut, and only
   a cut that keeps all 768 digits still sees which side it lies on. *)
let longest_midpoint () =
  let m =
    Exact.subtract (Exact.shift_left (Exact.of_int 1) 54) (Exact.of_int 1)
  in
  let midpoint = exact_decimal ~negative:false m (-1075) in
  Alcotest.check Alcotest.int "digits" 768
    (String.length (Exact.to_string midpoint.digits));
  check F64 (text midpoint) (Some 0x0020000000000000L);
  check F64 (text (nudged ~places:900 midpoint 1)) (Some 0x0020000000000000L);
  check F64 (text (nudged ~places:900 midpoint (-1)))
    (Some 0x001FFFFFFFFFFFFFL)

(* An f32 literal past the cut: the midpoint between 1 and 1 + 2^-23,
   then 900 zeros, then a 1 or nothing. *)
let long_f32 () =
  let midpoint = "1.000000059604644775390625" ^ String.make 900 '0' in
  check F32 midpoint (Some 0x3F800000L);
  check F32 (midpoint ^ "1") (Some 0x3F800001L)

(* Properties. *)

(* A finite pattern: an infinity or a NaN becomes its fraction alone. *)
let finite_pattern format =
  QCheck.Gen.map
    (fun bits ->
      let bits = Float_pattern.bits (Float_pattern.of_bits format bits) in
      match decode format bits with
      | Some _ -> bits
      | None -> Int64.logand bits (field_mask ((facts format).precision - 1)))
    QCheck.Gen.int64

let same format decimal bits =
  Option.equal Int64.equal (converted format (text decimal)) (Some bits)

let round_trip format =
  QCheck.Test.make
    ~count:300
    ~name:"exact decimal round trip"
    (QCheck.make ~print:(hex format) (finite_pattern format))
    (fun bits ->
      match decode format bits with
      | None -> false
      | Some (negative, m, k) ->
          same format (exact_decimal ~negative (unsigned m) k) bits)

(* A positive pattern below the largest finite one, so its neighbor above
   is finite. *)
let below_largest format =
  let facts = facts format in
  let largest_finite =
    Int64.sub
      (Int64.shift_left (field_mask facts.exponent_bits) (facts.precision - 1))
      1L
  in
  QCheck.Gen.map
    (fun bits ->
      let positive =
        Int64.logand bits (field_mask (Float_pattern.width format - 1))
      in
      if Int64.unsigned_compare positive largest_finite >= 0 then
        Int64.sub largest_finite 1L
      else positive)
    (finite_pattern format)

(* The neighbor above m * 2^k is the next pattern, (m + 1) * 2^k, also
   where it starts the next binade or leaves the subnormals; the midpoint
   is (2m + 1) * 2^(k-1).  A tie goes to the even significand, whose
   parity is the pattern's, the hidden bit being even. *)
let midpoints format =
  QCheck.Test.make
    ~count:300
    ~name:"midpoints round to even"
    (QCheck.make ~print:(hex format) (below_largest format))
    (fun bits ->
      match decode format bits with
      | None -> false
      | Some (_, m, k) ->
          let above = Int64.add bits 1L in
          let even =
            if Int64.equal (Int64.logand bits 1L) 0L then bits else above
          in
          let twice_plus_one =
            Exact.add (Exact.shift_left (unsigned m) 1) (Exact.of_int 1)
          in
          let midpoint = exact_decimal ~negative:false twice_plus_one (k - 1) in
          same format midpoint even
          && same format (nudged midpoint 1) above
          && same format (nudged midpoint (-1)) bits)

(* binary64 against the host's conversion, on decimals of 1 to 25 random
   digits across the whole range of exponents. *)
let random_decimal =
  QCheck.Gen.(
    map3
      (fun digits point exponent ->
        let digits = String.concat "" (List.map string_of_int digits) in
        let point = min point (String.length digits - 1) in
        Printf.sprintf
          "%s.%sE%d"
          (String.sub digits 0 (point + 1))
          (String.sub digits (point + 1) (String.length digits - point - 1)
          ^ "0")
          exponent)
      (list_size (int_range 1 25) (int_range 0 9))
      (int_range 0 24)
      (int_range (-345) 330))

let host_agrees =
  QCheck.Test.make
    ~count:2000
    ~name:"binary64 agrees with the host conversion"
    (QCheck.make ~print:Fun.id random_decimal)
    (fun written ->
      let ours =
        converted F64 (String.map (function '-' -> '~' | c -> c) written)
      in
      let host = float_of_string written in
      match ours with
      | Some bits -> Int64.equal bits (Int64.bits_of_float host)
      | None -> not (Float.is_finite host))

let vectors format cases () =
  List.iter (fun (text, expected) -> check format text expected) cases

let qcheck test =
  QCheck_alcotest.to_alcotest ~rand:(Random.State.make [| 11 |]) test

let () =
  Alcotest.run
    "float literal"
    [
      ( "vectors",
        [
          Alcotest.test_case "binary64" `Quick (vectors F64 f64_vectors);
          Alcotest.test_case "binary32" `Quick (vectors F32 f32_vectors);
          Alcotest.test_case "long literals" `Quick long_literals;
          Alcotest.test_case "subnormal ties" `Quick subnormal_ties;
          Alcotest.test_case "longest midpoint" `Quick longest_midpoint;
          Alcotest.test_case "long f32" `Quick long_f32;
        ] );
      ( "properties",
        List.map
          qcheck
          [
            round_trip F64;
            round_trip F32;
            midpoints F64;
            midpoints F32;
            host_agrees;
          ] );
    ]
