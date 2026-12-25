(* Interval: the integers a value can be (see the interface). *)

type t = { least : Exact.t; greatest : Exact.t }

let one = Exact.of_int 1
let at_most a b = Exact.compare a b <= 0
let less a b = Exact.compare a b < 0
let smaller a b = if at_most a b then a else b
let larger a b = if at_most a b then b else a
let point n = { least = n; greatest = n }
let power exponent = Exact.shift_left one exponent
let below n = Exact.subtract n one
let of_bits bits = { least = Exact.zero; greatest = below (power bits) }

let of_form form =
  let least, greatest = Integer_arithmetic.form_bounds form in
  { least; greatest }

let within inner outer =
  at_most outer.least inner.least && at_most inner.greatest outer.greatest

let holds_zero range = within (point Exact.zero) range

(* The numbers from [least] to [greatest], where there are any. *)
let between least greatest = if at_most least greatest then Some { least; greatest } else None
let meet a b = between (larger a.least b.least) (smaller a.greatest b.greatest)
let not_negative range =
  let up number = if Exact.compare number (Exact.of_int 0) < 0 then Exact.of_int 0 else number in
  { least = up range.least; greatest = up range.greatest }

let join a b = { least = smaller a.least b.least; greatest = larger a.greatest b.greatest }
let never_negative range = at_most Exact.zero range.least

(* The interval of [results], those of an operation at the corners of its
   operands' intervals, where it is monotone in each operand. *)
let corners results =
  match results with
  | [] -> None
  | first :: rest -> Some (List.fold_left join (point first) (List.map point rest))

let at_corners operation left right =
  corners
    (List.filter_map
       (fun (left, right) -> operation left right)
       [
         (left.least, right.least);
         (left.least, right.greatest);
         (left.greatest, right.least);
         (left.greatest, right.greatest);
       ])

(* [divisor] without 0, where it is never negative. *)
let positive divisor =
  if never_negative divisor then between (larger one divisor.least) divisor.greatest else None

let floor_modulo left divisor =
  let greatest = below divisor.greatest in
  {
    least = Exact.zero;
    greatest = (if never_negative left then smaller left.greatest greatest else greatest);
  }

let arithmetic (operation : Infix.arithmetic) left right =
  match operation with
  | Add ->
      Some
        {
          least = Exact.add left.least right.least;
          greatest = Exact.add left.greatest right.greatest;
        }
  | Subtract ->
      Some
        {
          least = Exact.subtract left.least right.greatest;
          greatest = Exact.subtract left.greatest right.least;
        }
  | Multiply -> at_corners (fun a b -> Some (Exact.multiply a b)) left right
  | Floor_divide -> Option.bind (positive right) (at_corners Exact.floor_divide left)
  | Floor_modulo -> Option.map (floor_modulo left) (positive right)
  | Float_divide -> None

(* The one count of a shift, where it is below the width [bits]. *)
let shift_count bits count =
  match Exact.to_small_int count.least with
  | Some number when Exact.equal count.least count.greatest && 0 <= number && number < bits ->
      Some number
  | Some _ | None -> None

let bitwise (operation : Core_ir.integer_operation) (form : Types.integer_form) left right =
  let both_never_negative = never_negative left && never_negative right in
  let shifted shift = Option.bind (shift_count form.bits right) shift in
  let shifted_right () =
    shifted (fun count -> at_corners Exact.floor_divide left (point (power count)))
  in
  match operation with
  | Quotient when both_never_negative -> arithmetic Floor_divide left right
  | Remainder when both_never_negative -> arithmetic Floor_modulo left right
  | And -> (
      match (never_negative left, never_negative right) with
      | true, true ->
          Some { least = Exact.zero; greatest = smaller left.greatest right.greatest }
      | true, false -> Some { least = Exact.zero; greatest = left.greatest }
      | false, true -> Some { least = Exact.zero; greatest = right.greatest }
      | false, false -> None)
  | (Or | Xor) when both_never_negative ->
      Some (of_bits (Exact.bit_length (larger left.greatest right.greatest)))
  | Low_product -> arithmetic Multiply left right
  | Shift_left ->
      shifted (fun count -> arithmetic Multiply left (point (power count)))
  | Shift_right_logical when never_negative left -> shifted_right ()
  (* An arithmetic shift reads the highest bit of an unsigned type as a
     sign. *)
  | Shift_right_arithmetic when form.signed || within left (of_bits (form.bits - 1)) ->
      shifted_right ()
  | Quotient | Remainder | Or | Xor | Shift_right_logical | Shift_right_arithmetic -> None

(* Comparisons, each as whether it holds and what holds of the operands
   where it does. *)

let same_point left right =
  Exact.equal left.least left.greatest && Exact.equal right.least right.greatest
  && Exact.equal left.least right.least

let rec decided (operation : Infix.operation) left right =
  let negated operation = Option.map not (decided operation left right) in
  match operation with
  | Ordering Less_than ->
      if less left.greatest right.least then Some true
      else if at_most right.greatest left.least then Some false
      else None
  | Ordering Greater_than -> decided (Ordering Less_than) right left
  | Ordering Less_or_equal -> negated (Ordering Greater_than)
  | Ordering Greater_or_equal -> negated (Ordering Less_than)
  | Equality Equal_to ->
      if same_point left right then Some true
      else if Option.is_none (meet left right) then Some false
      else None
  | Equality Not_equal_to -> negated (Equality Equal_to)
  | Arithmetic _ -> None

(* [range] without the one number of [other], where that is an end of it. *)
let without range other =
  let { least; greatest } = range in
  if not (Exact.equal other.least other.greatest) then Some range
  else if Exact.equal other.least least then between (Exact.add least one) greatest
  else if Exact.equal other.least greatest then between least (below greatest)
  else Some range

let rec refined (operation : Infix.operation) holds left right =
  let exchanged operation holds =
    Option.map (fun (right, left) -> (left, right)) (refined operation holds right left)
  in
  match (operation, holds) with
  | Ordering Less_than, true -> (
      match
        ( between left.least (smaller left.greatest (below right.greatest)),
          between (larger right.least (Exact.add left.least one)) right.greatest )
      with
      | Some left, Some right -> Some (left, right)
      | (Some _ | None), (Some _ | None) -> None)
  | Ordering Less_or_equal, true -> (
      match
        ( between left.least (smaller left.greatest right.greatest),
          between (larger right.least left.least) right.greatest )
      with
      | Some left, Some right -> Some (left, right)
      | (Some _ | None), (Some _ | None) -> None)
  | Ordering Greater_than, _ -> exchanged (Ordering Less_than) holds
  | Ordering Greater_or_equal, _ -> exchanged (Ordering Less_or_equal) holds
  | Ordering Less_than, false -> exchanged (Ordering Less_or_equal) true
  | Ordering Less_or_equal, false -> exchanged (Ordering Less_than) true
  | Equality Equal_to, true | Equality Not_equal_to, false ->
      Option.map (fun both -> (both, both)) (meet left right)
  | Equality Equal_to, false | Equality Not_equal_to, true -> (
      match (without left right, without right left) with
      | Some left, Some right -> Some (left, right)
      | (Some _ | None), (Some _ | None) -> None)
  | Arithmetic _, _ -> Some (left, right)
