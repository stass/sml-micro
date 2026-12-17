(* Float_literal: a decimal literal rounded once into binary32 or binary64.

   The literal is read as a sign, its significant digits and a power of
   ten, [scale]: its magnitude is digits * 10^scale.  That magnitude is a
   fraction of two exact integers (Exact); the conversion finds the
   exponent of the result's least significant bit, divides, and rounds the
   quotient by comparing twice the remainder with the divisor.  No step
   approximates, so the result is the correctly rounded one.

   The formats [L14, Tables D-1 and D-2]: a precision of p bits (24, 53)
   and an exponent field of w bits (8, 11), so emax = 2^(w-1) - 1 and
   emin = 1 - emax.  A finite float is m * 2^k with m < 2^p and k at least
   kmin = emin - (p - 1).  A normal one has m >= 2^(p-1) and is encoded
   with exponent field k - kmin + 1 and fraction m - 2^(p-1); a subnormal
   one, m < 2^(p-1) at k = kmin, with exponent field 0 and fraction m.  The
   largest k is kmax = emax - (p - 1).

   Bounds.  Every midpoint between neighboring floats of either format,
   the boundary to infinity and half the least subnormal included, is
   M * 2^j with M < 2^54 odd and j >= -1075.  For j < 0 it is
   M * 5^-j / 10^-j, where M * 5^-j is odd, so has no trailing zero, and
   lies below 2^54 * 5^1075 < 10^768; for j >= 0 it is an integer below
   2^1025 < 10^309.  So a midpoint has at most 768 significant digits.
   Cut a literal to its first [max_digits] significant digits t, and let u
   be the unit of the last digit kept: a midpoint strictly between t and
   t + u would have t's leading digit place, so its at most 768 digits
   would end at or above u's place, making it a multiple of u; so none
   lies there.  When a
   digit cut off is nonzero, the literal lies strictly between them, and
   so does t with one more digit 1: the two round alike.  So the reader
   keeps t and that 1, and the work no longer grows with the literal's
   length.  Then a magnitude of 10^309 or more lies above 2^1024 and
   overflows both formats, and one below 10^-325 lies below 2^-1075, half
   the least subnormal of either, and rounds to zero; neither needs a
   division, and the one that does meets powers of ten from 10^-1125 to
   10^308, a few thousand bits.  The exponent's own digits are read
   saturating at [exponent_limit], far past both bounds as long as the
   literal has far fewer digits than the limit, which Parse's 1 MiB
   bound on a source text guarantees.

   Entry point: [round].  Callers: typing, which refuses a literal that
   rounds to an infinity, and the evaluator. *)

let max_digits = 800

let exponent_limit = 1_000_000_000

(* The least power of ten that overflows both formats, and the power below
   which a magnitude rounds to zero in both (header). *)
let overflow_power = 309

let zero_power = -325

(* A format as the conversion uses it: the precision, and the least and
   greatest exponent of a float's least significant bit (header). *)
type parameters = { precision : int; least : int; greatest : int }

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
    least = emin - (precision - 1);
    greatest = emax - (precision - 1);
  }

(* Reading the text the lexer accepted. *)

type decimal = {
  negative : bool;
  digits : string;  (** significant: no leading or trailing zero *)
  scale : int;  (** the magnitude is [digits * 10^scale] *)
}

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false

let digit_value c = Char.code c - Char.code '0'

let malformed text =
  Internal_error.unlocated ("Float_literal: not a float literal: " ^ text)

(* The end of the run of digits that starts at [start]. *)
let digits_end text start =
  let rec walk index =
    if index < String.length text && is_digit text.[index] then
      walk (index + 1)
    else index
  in
  walk start

(* The exponent that starts at [start], after its letter: its value,
   saturating at [exponent_limit] either way, and where it ends. *)
let read_exponent text start =
  let negative = start < String.length text && Char.equal text.[start] '~' in
  let first = if negative then start + 1 else start in
  let stop = digits_end text first in
  if stop = first then malformed text;
  let magnitude = ref 0 in
  for index = first to stop - 1 do
    magnitude :=
      Int.min exponent_limit ((!magnitude * 10) + digit_value text.[index])
  done;
  ((if negative then - !magnitude else !magnitude), stop)

let is_exponent_letter text index =
  index < String.length text
  &&
  match text.[index] with
  | 'E' | 'e' -> true
  | _ -> false

(* [digits] without its leading and trailing zeros, the count of trailing
   zeros dropped added to [scale]; no digit for zero. *)
let significant ~negative digits scale =
  let length = String.length digits in
  let rec first index =
    if index < length && Char.equal digits.[index] '0' then first (index + 1)
    else index
  in
  let rec last index =
    if index >= 0 && Char.equal digits.[index] '0' then last (index - 1)
    else index
  in
  let start = first 0 and stop = last (length - 1) + 1 in
  if start >= stop then { negative; digits = ""; scale = 0 }
  else
    {
      negative;
      digits = String.sub digits start (stop - start);
      scale = scale + (length - stop);
    }

(* The header's cut to [max_digits] digits: the last digit of [digits] is
   not zero, so when the cut drops any digit it drops a nonzero one, and
   the digit 1 stands for them. *)
let cut decimal =
  let length = String.length decimal.digits in
  if length <= max_digits then decimal
  else
    {
      decimal with
      digits = String.sub decimal.digits 0 max_digits ^ "1";
      scale = decimal.scale + (length - max_digits - 1);
    }

let read text =
  let length = String.length text in
  let negative = length > 0 && Char.equal text.[0] '~' in
  let whole_start = if negative then 1 else 0 in
  let whole_end = digits_end text whole_start in
  if whole_end = whole_start then malformed text;
  let fraction_end =
    if whole_end < length && Char.equal text.[whole_end] '.' then begin
      let stop = digits_end text (whole_end + 1) in
      if stop = whole_end + 1 then malformed text;
      stop
    end
    else whole_end
  in
  let has_exponent = is_exponent_letter text fraction_end in
  let exponent, stop =
    if has_exponent then read_exponent text (fraction_end + 1)
    else (0, fraction_end)
  in
  (* An integer literal is never a float (design 4). *)
  if stop <> length || (fraction_end = whole_end && not has_exponent) then
    malformed text;
  let whole = String.sub text whole_start (whole_end - whole_start) in
  let fraction =
    if fraction_end = whole_end then ""
    else String.sub text (whole_end + 1) (fraction_end - whole_end - 1)
  in
  cut
    (significant
       ~negative
       (whole ^ fraction)
       (exponent - String.length fraction))

(* Exact arithmetic on the magnitude. *)

let ten = Exact.of_int 10

let times_ten n = Exact.multiply ten n

let power_of_ten count =
  let rec raise_to count acc =
    if count = 0 then acc else raise_to (count - 1) (times_ten acc)
  in
  raise_to count Exact.(of_int 1)

let integer_of_digits digits =
  String.fold_left
    (fun acc c -> Exact.add (times_ten acc) (Exact.of_int (digit_value c)))
    Exact.zero
    digits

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
    Internal_error.unlocated "Float_literal: a quotient past its bound";
  let against_half = Exact.compare (Exact.shift_left remainder 1) divisor in
  let odd = Int64.equal (Int64.logand quotient 1L) 1L in
  if against_half > 0 || (against_half = 0 && odd) then Int64.succ quotient
  else quotient

(* The pattern of m * 2^k (header), sign aside. *)
let encode parameters significand exponent =
  let hidden = Int64.shift_left 1L (parameters.precision - 1) in
  if Int64.compare significand hidden < 0 then begin
    if exponent <> parameters.least then
      Internal_error.unlocated "Float_literal: a subnormal above the least";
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

let round_magnitude parameters { digits; scale; negative = _ } =
  let length = String.length digits in
  if length = 0 then Some 0L
  else if length - 1 + scale >= overflow_power then None
  else if length + scale <= zero_power then Some 0L
  else
    let integer = integer_of_digits digits in
    if scale >= 0 then
      round_fraction
        parameters
        (Exact.multiply (power_of_ten scale) integer)
        (Exact.of_int 1)
    else round_fraction parameters integer (power_of_ten (-scale))

let round format text =
  let decimal = read text in
  let sign =
    if decimal.negative then
      Int64.shift_left 1L (Float_pattern.width format - 1)
    else 0L
  in
  Option.map
    (fun magnitude -> Float_pattern.of_bits format (Int64.logor sign magnitude))
    (round_magnitude (parameters format) decimal)
