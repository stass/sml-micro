(* Exact: integers of any size, as a sign and a magnitude.

   A magnitude is a natural number held as its digits in base 2^24, least
   significant first, with no zero digit at the most significant end: zero
   is the empty list and every number has one representation, so equal
   numbers have equal digits.  Base 2^24 keeps the product of two digits
   plus a carry well inside OCaml's 63-bit [int].  A zero is never
   negative.

   The evaluator's integers are at most 64 bits wide and a product of two
   of them at most 128, so a digit list is a few digits long.  The longest
   lists are Float_literal's, a few thousand bits, about 160 digits: the
   plain recursive walks below nest at most that many frames, and the
   bit-by-bit long division takes a few dozen steps per digit.  This is
   the oracle's arithmetic, so it is written to be obviously right, not
   fast.

   Read next: Integer_arithmetic, which applies an integer type's width to
   these exact results, and Float_literal, which rounds a decimal with
   them. *)

let digit_bits = 24

let digit_base = 1 lsl digit_bits

let digit_mask = digit_base - 1

(* Natural numbers: digit lists as described above. *)

(* [normalize digits] drops the zero digits at the most significant end. *)
let normalize digits =
  let rec drop_zeros = function
    | 0 :: rest -> drop_zeros rest
    | reversed -> reversed
  in
  List.rev (drop_zeros (List.rev digits))

(* [natural_add_carry a b carry] is [a + b + carry], for a carry below the
   base. *)
let rec natural_add_carry a b carry =
  match (a, b) with
  | [], [] -> if carry = 0 then [] else [ carry ]
  | digit :: rest, [] | [], digit :: rest ->
      let sum = digit + carry in
      (sum land digit_mask) :: natural_add_carry rest [] (sum lsr digit_bits)
  | x :: a_rest, y :: b_rest ->
      let sum = x + y + carry in
      (sum land digit_mask)
      :: natural_add_carry a_rest b_rest (sum lsr digit_bits)

let natural_add a b = natural_add_carry a b 0

let natural_compare a b =
  let by_length = Int.compare (List.length a) (List.length b) in
  if by_length <> 0 then by_length
  else List.compare Int.compare (List.rev a) (List.rev b)

let larger_subtracted () =
  Internal_error.unlocated "Exact: a larger number subtracted from a smaller"

(* [natural_subtract a b] is [a - b], for [a >= b]. *)
let natural_subtract a b =
  let rec subtract a b borrow =
    match (a, b) with
    | [], [] -> if borrow = 0 then [] else larger_subtracted ()
    | [], _ :: _ -> larger_subtracted ()
    | x :: a_rest, [] -> digit x 0 a_rest [] borrow
    | x :: a_rest, y :: b_rest -> digit x y a_rest b_rest borrow
  and digit x y a_rest b_rest borrow =
    let difference = x - y - borrow in
    if difference < 0 then (difference + digit_base) :: subtract a_rest b_rest 1
    else difference :: subtract a_rest b_rest 0
  in
  normalize (subtract a b 0)

(* [natural_scale digits factor] is [digits * factor], for one digit
   [factor]. *)
let natural_scale digits factor =
  let rec scale digits carry =
    match digits with
    | [] -> if carry = 0 then [] else [ carry ]
    | digit :: rest ->
        let product = (digit * factor) + carry in
        (product land digit_mask) :: scale rest (product lsr digit_bits)
  in
  normalize (scale digits 0)

(* [at_place place digits] shifts [digits] up by the zero digits of
   [place]; zero stays zero. *)
let at_place place digits =
  match digits with
  | [] -> []
  | _ :: _ -> place @ digits

(* Schoolbook multiplication: the sum, over the digits of [a], of [b]
   scaled by the digit and shifted to the digit's place. *)
let natural_multiply a b =
  let rec sum_of_rows a place =
    match a with
    | [] -> []
    | digit :: rest ->
        natural_add
          (at_place place (natural_scale b digit))
          (sum_of_rows rest (0 :: place))
  in
  sum_of_rows a []

(* Binary long division of [a] by a nonzero [b]: the bits of [a], most
   significant first, shift into the remainder, and the quotient gains a 1
   bit wherever the remainder reaches [b]. *)
let natural_divide a b =
  let quotient = ref [] in
  let remainder = ref [] in
  let shift_in_bits digit =
    for bit = digit_bits - 1 downto 0 do
      let next_bit = (digit lsr bit) land 1 in
      remainder := natural_add_carry !remainder !remainder next_bit;
      quotient := natural_add !quotient !quotient;
      if natural_compare !remainder b >= 0 then begin
        remainder := natural_subtract !remainder b;
        quotient := natural_add_carry !quotient [] 1
      end
    done
  in
  List.iter shift_in_bits (List.rev a);
  (!quotient, !remainder)

(* Integers. *)

type t = { negative : bool; magnitude : int list }

let zero = { negative = false; magnitude = [] }

(* [signed ~negative magnitude] keeps a zero non-negative. *)
let signed ~negative magnitude =
  match magnitude with
  | [] -> zero
  | _ :: _ -> { negative; magnitude }

let of_unsigned_int64 bits =
  let rec digits bits =
    if Int64.equal bits 0L then []
    else
      Int64.to_int (Int64.logand bits (Int64.of_int digit_mask))
      :: digits (Int64.shift_right_logical bits digit_bits)
  in
  { negative = false; magnitude = digits bits }

let negate n = signed ~negative:(not n.negative) n.magnitude

(* An OCaml [int] fits an [Int64] and so does its negation, [min_int]'s
   included. *)
let of_int n =
  let wide = Int64.of_int n in
  if n >= 0 then of_unsigned_int64 wide
  else negate (of_unsigned_int64 (Int64.neg wide))

let one = of_int 1

let add a b =
  if Bool.equal a.negative b.negative then
    signed ~negative:a.negative (natural_add a.magnitude b.magnitude)
  else if natural_compare a.magnitude b.magnitude >= 0 then
    signed ~negative:a.negative (natural_subtract a.magnitude b.magnitude)
  else signed ~negative:b.negative (natural_subtract b.magnitude a.magnitude)

let subtract a b = add a (negate b)

let multiply a b =
  signed
    ~negative:(not (Bool.equal a.negative b.negative))
    (natural_multiply a.magnitude b.magnitude)

let compare a b =
  match (a.negative, b.negative) with
  | false, true -> 1
  | true, false -> -1
  | false, false -> natural_compare a.magnitude b.magnitude
  | true, true -> natural_compare b.magnitude a.magnitude

let equal a b = compare a b = 0

(* Floor division from the division of the magnitudes, which truncates:
   when the signs differ and the remainder is not zero, the truncated
   quotient lies above the floor by one, and the remainder takes the
   divisor's sign by adding the divisor. *)
let floor_division a b =
  match b.magnitude with
  | [] -> None
  | _ :: _ ->
      let quotient, remainder = natural_divide a.magnitude b.magnitude in
      let signs_differ = not (Bool.equal a.negative b.negative) in
      let truncated_quotient = signed ~negative:signs_differ quotient in
      let truncated_remainder = signed ~negative:a.negative remainder in
      if signs_differ && not (List.is_empty remainder) then
        Some (subtract truncated_quotient one, add truncated_remainder b)
      else Some (truncated_quotient, truncated_remainder)

let floor_divide a b = Option.map fst (floor_division a b)

let floor_modulo a b = Option.map snd (floor_division a b)

(* Whole digits of the count as zero digits below, then the rest of it as
   a one-digit factor. *)
let shift_left n count =
  if count < 0 then Internal_error.unlocated "Exact: a negative shift";
  let place = List.init (count / digit_bits) (fun _ -> 0) in
  let factor = 1 lsl (count mod digit_bits) in
  signed
    ~negative:n.negative
    (at_place place (natural_scale n.magnitude factor))

let bit_length n =
  let rec bits_of digit = if digit = 0 then 0 else 1 + bits_of (digit lsr 1) in
  match List.rev n.magnitude with
  | [] -> 0
  | top :: lower -> (List.length lower * digit_bits) + bits_of top

(* Short division by a nonzero one-digit [divisor], from the most
   significant digit down: one pass, where [natural_divide] takes one per
   bit.  A digit below the base shifted up by one digit, plus a remainder
   below the divisor, stays below 2^48. *)
let natural_divide_digit digits divisor =
  let quotient, remainder =
    List.fold_left
      (fun (quotient, remainder) digit ->
        let current = (remainder lsl digit_bits) lor digit in
        ((current / divisor) :: quotient, current mod divisor))
      ([], 0)
      (List.rev digits)
  in
  (normalize quotient, remainder)

(* One decimal digit per short division by 10: a float literal's exact
   decimal runs to hundreds of digits. *)
let to_string n =
  let rec digits magnitude decimal =
    match magnitude with
    | [] -> decimal
    | _ :: _ ->
        let quotient, remainder = natural_divide_digit magnitude 10 in
        digits quotient (string_of_int remainder :: decimal)
  in
  let decimal =
    match n.magnitude with
    | [] -> "0"
    | _ :: _ -> String.concat "" (digits n.magnitude [])
  in
  if n.negative then "~" ^ decimal else decimal

let to_small_int n =
  let magnitude =
    match n.magnitude with
    | [] -> Some 0
    | [ low ] -> Some low
    | [ low; high ] -> Some (low + (high lsl digit_bits))
    | _ :: _ :: _ :: _ -> None
  in
  Option.map (fun m -> if n.negative then -m else m) magnitude

let low_bits n =
  let magnitude =
    List.fold_right
      (fun digit acc ->
        Int64.logor (Int64.shift_left acc digit_bits) (Int64.of_int digit))
      n.magnitude 0L
  in
  if n.negative then Int64.neg magnitude else magnitude
