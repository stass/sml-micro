(* Integer_arithmetic: design 4's integer operations, as an exact result
   (Exact) and then the width of the type it is computed at.  The width is
   read from Types.integer_range, the one statement of each type's values:
   a type with no negative value is unsigned, and its modulus is one more
   than its largest value.  Callers: the evaluator (Eval). *)

type fault = Overflow | Divide_by_zero

(* How a type's width applies to an exact result. *)
type width =
  | Checked of { lowest : Exact.t; highest : Exact.t }
      (** signed: a result outside the range faults *)
  | Modular of { modulus : Exact.t }  (** unsigned: modulo [2^width] *)

let width integer =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  let highest = Exact.of_unsigned_int64 positive_limit in
  if Int64.equal negative_limit 0L then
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
