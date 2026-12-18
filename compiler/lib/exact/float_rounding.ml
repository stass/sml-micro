(* Float_rounding: exact numbers into and out of binary32 and binary64.

   The formats [L14, Tables D-1 and D-2]: a precision of p bits (24, 53)
   and an exponent field of w bits (8, 11), so emax = 2^(w-1) - 1 and
   emin = 1 - emax.  A finite float is m * 2^k with m < 2^p and k at least
   kmin = emin - (p - 1).  A normal one has m >= 2^(p-1) and is encoded
   with exponent field k - kmin + 1 and fraction m - 2^(p-1); a subnormal
   one, m < 2^(p-1) at k = kmin, with exponent field 0 and fraction m.  The
   largest k is kmax = emax - (p - 1); the exponent field of all ones holds
   the infinities (fraction 0) and the NaNs.

   Into a format: a positive fraction of two exact integers.  The
   conversion finds the exponent of the result's least significant bit,
   divides, and rounds the quotient by comparing twice the remainder with
   the divisor.  No step approximates, so the result is the correctly
   rounded one.

   Out of a format: the pattern decoded into m and k, so the number is
   m * 2^k exactly; for k < 0 the integer part is a floor division by
   2^-k, and the remainder decides the other roundings. *)

(* A format as the conversion uses it: the precision, the width of the
   exponent field, and the least and greatest exponent of a float's least
   significant bit (header). *)
type parameters = {
  precision : int;
  exponent_bits : int;
  least : int;
  greatest : int;
}

let parameters (format : Float_pattern.format) =
  let precision, exponent_bits =
    match format with
    | F32 -> (24, 8)
    | F64 -> (53, 11)
  in
  let emax = (1 lsl (exponent_bits - 1)) - 1 in
  let emin = 1 - emax in
  {
    precision;
    exponent_bits;
    least = emin - (precision - 1);
    greatest = emax - (precision - 1);
  }

let one = Exact.of_int 1

let sign_bit format = Int64.shift_left 1L (Float_pattern.width format - 1)

let signed format ~negative magnitude =
  Float_pattern.of_bits format
    (if negative then Int64.logor (sign_bit format) magnitude else magnitude)

(* The pattern of an infinity, sign aside: the exponent field all ones. *)
let infinity_magnitude parameters =
  Int64.shift_left
    (Int64.of_int ((1 lsl parameters.exponent_bits) - 1))
    (parameters.precision - 1)

(* [numerator >= denominator * 2^power], with no negative shift. *)
let at_least_power numerator denominator power =
  if power >= 0 then
    Exact.compare numerator (Exact.shift_left denominator power) >= 0
  else Exact.compare (Exact.shift_left numerator (-power)) denominator >= 0

(* [floor (log2 (numerator / denominator))] for positive operands.  With
   bit lengths a and c, the fraction lies strictly between 2^(a-c-1) and
   2^(a-c+1), so the answer is a - c or one less. *)
let floor_log2 numerator denominator =
  let estimate = Exact.bit_length numerator - Exact.bit_length denominator in
  if at_least_power numerator denominator estimate then estimate
  else estimate - 1

(* [dividend / divisor] rounded to nearest with ties to even, for a
   quotient below 2^bits.  Restoring division over the quotient's bits
   alone, highest first: the operands run to a few thousand bits, the
   quotient to [precision], so the work grows with the quotient. *)
let round_quotient dividend divisor bits =
  let rec divide bit quotient remainder =
    if bit < 0 then (quotient, remainder)
    else
      let place = Exact.shift_left divisor bit in
      if Exact.compare remainder place >= 0 then
        divide
          (bit - 1)
          (Int64.logor quotient (Int64.shift_left 1L bit))
          (Exact.subtract remainder place)
      else divide (bit - 1) quotient remainder
  in
  let quotient, remainder = divide (bits - 1) 0L dividend in
  if Exact.compare remainder divisor >= 0 then
    Internal_error.unlocated "Float_rounding: a quotient past its bound";
  let against_half = Exact.compare (Exact.shift_left remainder 1) divisor in
  let odd = Int64.equal (Int64.logand quotient 1L) 1L in
  if against_half > 0 || (against_half = 0 && odd) then Int64.succ quotient
  else quotient

(* The pattern of m * 2^k (header), sign aside. *)
let encode parameters significand exponent =
  let hidden = Int64.shift_left 1L (parameters.precision - 1) in
  if Int64.compare significand hidden < 0 then begin
    if exponent <> parameters.least then
      Internal_error.unlocated "Float_rounding: a subnormal above the least";
    significand
  end
  else
    Int64.logor
      (Int64.shift_left
         (Int64.of_int (exponent - parameters.least + 1))
         (parameters.precision - 1))
      (Int64.sub significand hidden)

(* The magnitude [numerator / denominator], positive, rounded: the
   exponent k of its least significant bit is the one that leaves p bits
   above it, or kmin, so the quotient by 2^k lies below 2^p; it is
   rounded, and a rounding up to 2^p carries into k. *)
let round_fraction parameters numerator denominator =
  let exponent =
    Int.max
      parameters.least
      (floor_log2 numerator denominator - (parameters.precision - 1))
  in
  let dividend, divisor =
    if exponent >= 0 then (numerator, Exact.shift_left denominator exponent)
    else (Exact.shift_left numerator (-exponent), denominator)
  in
  let significand = round_quotient dividend divisor parameters.precision in
  let carried =
    Int64.equal significand (Int64.shift_left 1L parameters.precision)
  in
  let significand, exponent =
    if carried then (Int64.shift_right_logical significand 1, exponent + 1)
    else (significand, exponent)
  in
  if exponent > parameters.greatest then None
  else Some (encode parameters significand exponent)

let round format ~negative numerator denominator =
  if Exact.compare numerator Exact.zero < 0
     || Exact.compare denominator Exact.zero <= 0
  then Internal_error.unlocated "Float_rounding: a fraction of another sign";
  let magnitude =
    if Exact.equal numerator Exact.zero then Some 0L
    else round_fraction (parameters format) numerator denominator
  in
  Option.map (signed format ~negative) magnitude

let of_integer format n =
  let negative = Exact.compare n Exact.zero < 0 in
  match round format ~negative (if negative then Exact.negate n else n) one with
  | Some pattern -> pattern
  | None -> signed format ~negative (infinity_magnitude (parameters format))

type rounding = Floor | Ceiling | Truncate | Nearest

let name = function
  | Floor -> "floor"
  | Ceiling -> "ceil"
  | Truncate -> "trunc"
  | Nearest -> "round"

(* A finite pattern as its number, (-1)^negative * significand *
   2^exponent (header); [None] for an infinity or a NaN. *)
let decode pattern =
  let format = Float_pattern.format pattern in
  let parameters = parameters format in
  let bits = Float_pattern.bits pattern in
  let fraction_bits = parameters.precision - 1 in
  let fraction =
    Int64.logand bits (Int64.pred (Int64.shift_left 1L fraction_bits))
  in
  let field =
    Int64.to_int
      (Int64.shift_right_logical
         (Int64.logand bits (Int64.lognot (sign_bit format)))
         fraction_bits)
  in
  let negative = not (Int64.equal (Int64.logand bits (sign_bit format)) 0L) in
  if field = (1 lsl parameters.exponent_bits) - 1 then None
  else
    let significand, exponent =
      if field = 0 then (fraction, parameters.least)
      else
        ( Int64.logor fraction (Int64.shift_left 1L fraction_bits),
          field + parameters.least - 1 )
    in
    let magnitude = Exact.of_unsigned_int64 significand in
    Some ((if negative then Exact.negate magnitude else magnitude), exponent)

(* [Exact.floor_divide] and [floor_modulo] by a power of two, never
   zero. *)
let by_power n power =
  let divisor = Exact.shift_left one power in
  match (Exact.floor_divide n divisor, Exact.floor_modulo n divisor) with
  | Some quotient, Some remainder -> (quotient, remainder, divisor)
  | None, _ | _, None ->
      Internal_error.unlocated "Float_rounding: a division by zero"

let is_even n =
  match Exact.floor_modulo n (Exact.of_int 2) with
  | Some remainder -> Exact.equal remainder Exact.zero
  | None -> Internal_error.unlocated "Float_rounding: a division by zero"

(* [n * 2^exponent] rounded to an integer.  For a negative exponent the
   floor of the quotient and its non-negative remainder decide: the
   number lies at the floor exactly when the remainder is 0, else between
   it and the next integer, and twice the remainder against the divisor
   tells which of the two is nearer. *)
let round_to_integer rounding n exponent =
  if exponent >= 0 then Exact.shift_left n exponent
  else
    let floor, remainder, divisor = by_power n (-exponent) in
    let above = Exact.add floor one in
    let exact = Exact.equal remainder Exact.zero in
    match rounding with
    | Floor -> floor
    | Ceiling -> if exact then floor else above
    | Truncate ->
        if exact || Exact.compare n Exact.zero >= 0 then floor else above
    | Nearest ->
        let against_half =
          Exact.compare (Exact.shift_left remainder 1) divisor
        in
        if against_half < 0 then floor
        else if against_half > 0 then above
        else if is_even floor then floor
        else above

let to_integer rounding pattern =
  Option.map
    (fun (n, exponent) -> round_to_integer rounding n exponent)
    (decode pattern)
