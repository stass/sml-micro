(* Integer_arithmetic: SMLMicro's integer operations, as an exact result
   (Exact) and then the width of the type it is computed at.  The width,
   the signedness and the range are read from Types.integer_form and
   Types.integer_range, which derives from it: an unsigned type's modulus
   is one more than its largest value.  Callers: the evaluator (Eval). *)

type fault = Overflow | Divide_by_zero

(* How a type's width applies to an exact result. *)
type width =
  | Checked of { lowest : Exact.t; highest : Exact.t }
      (** signed: a result outside the range faults *)
  | Modular of { modulus : Exact.t }  (** unsigned: modulo [2^width] *)

let width integer =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  let highest = Exact.of_unsigned_int64 positive_limit in
  if not (Types.integer_form integer).signed then
    Modular { modulus = Exact.add highest (Exact.of_int 1) }
  else
    Checked
      { lowest = Exact.negate (Exact.of_unsigned_int64 negative_limit);
        highest }

let between ~lowest ~highest n =
  Exact.compare lowest n <= 0 && Exact.compare n highest <= 0

let fits integer n =
  match width integer with
  | Checked { lowest; highest } -> between ~lowest ~highest n
  | Modular { modulus } ->
      Exact.compare Exact.zero n <= 0 && Exact.compare n modulus < 0

let form_holds ~(source : Types.integer_form) ~(target : Types.integer_form) =
  if source.signed = target.signed then target.bits >= source.bits
  else (not source.signed) && target.bits > source.bits

let form_fits (form : Types.integer_form) n =
  let below bits = Exact.shift_left (Exact.of_int 1) bits in
  if form.signed then
    let limit = below (form.bits - 1) in
    Exact.compare (Exact.negate limit) n <= 0 && Exact.compare n limit < 0
  else Exact.compare Exact.zero n <= 0 && Exact.compare n (below form.bits) < 0

let literal integer ~negative magnitude =
  let unsigned = Exact.of_unsigned_int64 magnitude in
  let value = if negative then Exact.negate unsigned else unsigned in
  if fits integer value then Some value else None

(* [reduce modulus n] is [n] modulo a positive [modulus]. *)
let reduce modulus n =
  match Exact.floor_modulo n modulus with
  | Some reduced -> reduced
  | None -> Internal_error.unlocated "Integer_arithmetic: a zero modulus"

(* The width of [integer] applied to an exact result. *)
let within integer exact =
  match width integer with
  | Checked { lowest; highest } ->
      if between ~lowest ~highest exact then Ok exact else Error Overflow
  | Modular { modulus } -> Ok (reduce modulus exact)

(* A floored division or modulo: a zero divisor faults before the width
   applies. *)
let divide integer floored a b =
  match floored a b with
  | None -> Error Divide_by_zero
  | Some exact -> within integer exact

let arithmetic integer (operation : Infix.arithmetic) a b =
  match operation with
  | Add -> within integer (Exact.add a b)
  | Subtract -> within integer (Exact.subtract a b)
  | Multiply -> within integer (Exact.multiply a b)
  | Floor_divide -> divide integer Exact.floor_divide a b
  | Floor_modulo -> divide integer Exact.floor_modulo a b
  | Float_divide ->
      Internal_error.unlocated "Integer_arithmetic: `/` at an integer type"

(* [~ a] and [abs a]: [0 - a], checked or modular as the type is, and
   [abs] of a nonnegative value is the value. *)
let negate integer a = within integer (Exact.negate a)

let absolute integer a =
  if Exact.compare a Exact.zero < 0 then negate integer a else Ok a

(* [quot] truncates toward zero: the floored quotient, one nearer zero
   when the division is inexact and the operands' signs differ; [rem] is
   what is left, [a - b * quot a b], with the sign of [a]. *)
let truncated_quotient a b =
  match (Exact.floor_divide a b, Exact.floor_modulo a b) with
  | Some floored, Some remainder ->
      let inexact = not (Exact.equal remainder Exact.zero) in
      let signs_differ =
        Exact.compare a Exact.zero < 0 <> (Exact.compare b Exact.zero < 0)
      in
      Some
        (if inexact && signs_differ then Exact.add floored (Exact.of_int 1)
         else floored)
  | None, _ | _, None -> None

let quotient integer a b =
  match truncated_quotient a b with
  | None -> Error Divide_by_zero
  | Some quotient -> within integer quotient

(* A remainder is smaller than its divisor, so it always fits. *)
let remainder (_ : Types.integer) a b =
  match truncated_quotient a b with
  | None -> Error Divide_by_zero
  | Some quotient -> Ok (Exact.subtract a (Exact.multiply b quotient))

(* Bit patterns.  A value of a [bits]-bit type has one pattern: its low
   [bits] bits in two's complement, held in an [Int64] (Exact.low_bits).
   The bit operations and the shifts act on patterns, and a result
   pattern reads back as a value of the type: sign-extended at a signed
   type, so above the signed maximum it is negative. *)

let bits integer = (Types.integer_form integer).bits

let signed integer = (Types.integer_form integer).signed

(* The value of a pattern: its low [bits] bits, sign-extended at a
   signed type. *)
let of_pattern integer pattern =
  let unused = 64 - bits integer in
  let placed = Int64.shift_left pattern unused in
  if signed integer then
    let value = Int64.shift_right placed unused in
    if Int64.compare value 0L >= 0 then Exact.of_unsigned_int64 value
    else Exact.negate (Exact.of_unsigned_int64 (Int64.neg value))
  else Exact.of_unsigned_int64 (Int64.shift_right_logical placed unused)

let bitwise integer (operation : Primitive.bitwise) a b =
  let combine =
    match operation with
    | And -> Int64.logand
    | Or -> Int64.logor
    | Xor -> Int64.logxor
  in
  of_pattern integer (combine (Exact.low_bits a) (Exact.low_bits b))

let complement integer a = of_pattern integer (Int64.lognot (Exact.low_bits a))

let truncate integer a = of_pattern integer (Exact.low_bits a)

(* A count at or past the width moves every bit out: 0, or for an
   arithmetic right shift the sign bit in every place, which a shift by
   [width - 1] gives. *)
let shift integer (direction : Primitive.shift) a count =
  let width = bits integer in
  let by =
    match Exact.to_small_int count with
    | Some small when small < width -> small
    | Some _ | None -> width
  in
  let pattern = Exact.low_bits a in
  let shifted =
    match direction with
    | Left -> if by = width then 0L else Int64.shift_left pattern by
    | Right_logical ->
        if by = width then 0L
        else
          (* The pattern's own bits only: clear those above the width
             before they move down. *)
          let unused = 64 - width in
          Int64.shift_right_logical
            (Int64.shift_right_logical (Int64.shift_left pattern unused) unused)
            by
    | Right_arithmetic ->
        let unused = 64 - width in
        let extended =
          Int64.shift_right (Int64.shift_left pattern unused) unused
        in
        Int64.shift_right extended (min by (width - 1))
  in
  of_pattern integer shifted
