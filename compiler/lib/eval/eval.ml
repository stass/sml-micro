(* Eval: the reference evaluator; eval.mli states its contract.

   The walk.  [evaluate] dispatches an expression to one function per
   construct; [apply_function] applies a function value to its argument;
   [declaration] evaluates a declaration into a scope; [matches] is the
   pattern match, a quiet query.  Every stop (a language fault, a refusal,
   the depth bound, the step bound) raises [Stop_at] at its expression,
   and [program] catches it once per top-level declaration, which it
   adds.  A state a
   checked program never reaches (an unbound variable, a match no rule
   covers, an operand of the wrong shape) stops at the typing library's
   internal-error funnel, never with a value.

   Depth.  [depth] counts the evaluations open around an expression.  An
   operand, a component, a subject, a condition and a definition are
   evaluated at [depth + 1], since the host stack holds the evaluation
   that waits for them.  An expression in tail position is evaluated at
   [depth], by an OCaml tail call through [apply_function] and the rule
   and clause choosers, so it takes no host stack either.  Nothing may be
   evaluated in tail position inside an exception handler, which would
   keep the frame.  So that the depth bounds the host stack, each open
   evaluation holds a fixed number of host frames: a walk over the parts
   of one construct that evaluates them (components, fields) is a loop
   with an accumulator, never a recursion that keeps a frame per part.

   Read next: Value (values), Integer_arithmetic (integer operations). *)

(* Deep enough for any recursion a process could make on a device, whose
   frames use far less than the evaluator's; shallow enough that the
   host stack OCaml grows for it stays within its default limit. *)
let max_depth = 100_000

type unsupported = Eval_types.unsupported

type stop = Eval_types.stop

type stopped = Eval_types.stopped

type binding = Eval_types.binding

type outcome = Eval_types.outcome

exception Stop_at of { stop : Eval_types.stop; at : Span.t }

let stop_at at stop = raise (Stop_at { stop; at })

(* The build-time step bound (design 8): the steps the evaluation of all
   the program's top-level values may take together, the Basis's
   included.  Each step does at most a fixed amount of work and
   allocation, up to the logarithm of the scope's size, so the figure
   bounds the build's time and the memory the evaluator holds; test_eval's
   "steps" cases hold the allocation of a step at 400 bytes. *)
let step_bound = 10_000_000

(* One evaluation's state: its bound, the steps it may still take, and
   whether it is build-time evaluation, which refuses what design 8's
   "What may run" leaves out, or the program running, which refuses
   nothing. *)
type run = {
  bound : int;
  mutable steps_left : int;
  build_time : bool;
  stamps : stamps;
}

(* The stamp the next object gets (Value), shared by the runs of one
   [program], so no two of its objects hold one stamp. *)
and stamps = { mutable next_stamp : int }

let start ~build_time stamps bound =
  { bound; steps_left = bound; build_time; stamps }

(* A stamp for an object [run] builds, drawn in the order the run builds
   its objects, so stamps are a function of the program. *)
let stamp run =
  let drawn = run.stamps.next_stamp in
  run.stamps.next_stamp <- drawn + 1;
  drawn

let steps run = run.bound - run.steps_left

(* [charge run span count] takes [count] steps, or stops at [span] when
   fewer are left. *)
let charge run span count =
  if count > run.steps_left then stop_at span (Step_bound run.bound)
  else run.steps_left <- run.steps_left - count

let not_a span what =
  Internal_error.at span ("Eval: a value that is not " ^ what)

(* Values. *)

let unit = Value.Record (Iarray.of_list [])

(* The values built once for every run hold the first stamps; a run draws
   the others from [first_drawn_stamp]. *)
let true_value =
  Value.Constructed { con = Constructor.bool_true; arg = None; stamp = 0 }

let false_value =
  Value.Constructed { con = Constructor.bool_false; arg = None; stamp = 1 }

let nil = Value.Constructed { con = Constructor.nil; arg = None; stamp = 2 }
let none = Value.Constructed { con = Constructor.none; arg = None; stamp = 3 }
let first_drawn_stamp = 4
let bool b = if b then true_value else false_value

let tuple components = Value.Record (Iarray.of_list components)

let cons run head tail =
  Value.Constructed
    { con = Constructor.cons; arg = Some (tuple [ head; tail ]);
      stamp = stamp run }

(* The list of the elements, first first, built from its end by a loop. *)
let list_value run elements =
  List.fold_left (Fun.flip (cons run)) nil (List.rev elements)

let truth span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.bool_true ->
      true
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.bool_false ->
      false
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a bool"

let record_fields span (value : Value.t) =
  match value with
  | Record fields -> fields
  | Integer _ | Float _ | Char _ | String _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a record"

(* The field at [position] (Typed_tree.position): a value's fields stand
   in its type's label order, so finding one reads no label. *)
let field span fields position =
  if position < Iarray.length fields then Iarray.get fields position
  else Internal_error.at span "Eval: a record without the field at a position"

(* The two fields of a pair: [x :: xs] holds [(x, xs)], an operator's
   operation applies to [(a, b)]. *)
let pair span (value : Value.t) =
  match value with
  | Record fields when Iarray.length fields = 2 ->
      (Iarray.get fields 0, Iarray.get fields 1)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a pair"

(* The cell at the head of a list value. *)
type list_cell = Nil_cell | Cons_cell of { head : Value.t; tail : Value.t }

let list_cell span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.nil ->
      Nil_cell
  | Constructed { con; arg = Some cell; _ }
    when Constructor.equal con Constructor.cons ->
      let head, tail = pair span cell in
      Cons_cell { head; tail }
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a list"

(* A list value's length, by a loop along its spine that keeps nothing. *)
let list_length span value =
  let rec walk value length =
    match list_cell span value with
    | Nil_cell -> length
    | Cons_cell { tail; head = _ } -> walk tail (length + 1)
  in
  walk value 0

(* A list value's elements, by a loop along its spine. *)
let list_elements span value =
  let rec walk value elements =
    match list_cell span value with
    | Nil_cell -> List.rev elements
    | Cons_cell { head; tail } -> walk tail (head :: elements)
  in
  walk value []

(* Literals: the value typing decided. *)
let literal_value (literal : Typed_tree.literal) : Value.t =
  match literal with
  | Integer_value { value; at = _ } -> Integer value
  | Float_value pattern -> Float pattern
  | Char_value c -> Char c
  | String_value s -> String s

(* Operations: design 4's [=] on scalars, arithmetic and ordering. *)

let operands span (arg : Value.t) = pair span arg

let integer_of span (value : Value.t) =
  match value with
  | Integer n -> n
  | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "an integer"

let float_of span (value : Value.t) =
  match value with
  | Float pattern -> pattern
  | Integer _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a float"

(* A float that typing gave [format]; one of the other format is a typing
   or elaboration mistake.  Float_arithmetic checks its own operands, so
   only the primitives that read a pattern elsewhere check here. *)
let float_at span format value =
  let pattern = float_of span value in
  if Float_pattern.format pattern <> format then
    Internal_error.at span "Eval: a float of the other format";
  pattern

let char_of span (value : Value.t) =
  match value with
  | Char c -> c
  | Integer _ | Float _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a char"

let string_of span (value : Value.t) =
  match value with
  | String s -> s
  | Integer _ | Float _ | Char _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a string"

(* The cell a ref value names. *)
let cell_of span (value : Value.t) =
  match value with
  | Ref cell -> cell
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Array _ | Vector _ | Function _ ->
      not_a span "a ref"

(* The locations an array value names. *)
let slots_of span (value : Value.t) =
  match value with
  | Array array -> array.slots
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Vector _ | Function _ ->
      not_a span "an array"

let elements_of span (value : Value.t) =
  match value with
  | Vector { elements; _ } -> elements
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Function _ ->
      not_a span "a vector"

(* An [int] index or length as a host integer; typing gave it [int], so
   it fits one. *)
let int_of span value =
  match Exact.to_small_int (integer_of span value) with
  | Some n -> n
  | None -> Internal_error.at span "Eval: an int outside the host's integers"

(* [index] when it lies inside [length] elements; else the [Bounds] fault
   of SML's [Subscript] (design 4, "Failure model"). *)
let checked_index span ~length index =
  let index = int_of span index in
  if index < 0 || index >= length then stop_at span (Fault Bounds) else index

(* A new object of [length] elements, which first takes a step per
   element, so the step bound limits what is allocated before it is
   (design 8, "The build-time step bound"); [Bounds] for a negative
   length, where SML raises [Size] (design 4, "Vectors"). *)
let checked_length run span length =
  let length = int_of span length in
  if length < 0 then stop_at span (Fault Bounds);
  charge run span length;
  length

(* [=] compares the scalars typing admits it on: integers, characters,
   nullary constructors (bool and every nullary enum) and unit. *)
let nullary_of span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ } -> con
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a constructor without an argument"

let is_unit span (value : Value.t) =
  match value with
  | Record fields when Iarray.length fields = 0 -> true
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "unit"

(* [unit]'s one value is equal to itself; an enumeration's values ([bool],
   a nullary enum) are equal when they are the same constructor. *)
let equal span (at : Primitive.equality_type) a b =
  match at with
  | Equal_integer _ -> Exact.equal (integer_of span a) (integer_of span b)
  | Equal_char ->
      Source_text.compare_character (char_of span a) (char_of span b) = 0
  | Equal_unit -> is_unit span a && is_unit span b
  | Equal_constructor ->
      Constructor.equal (nullary_of span a) (nullary_of span b)

let integer_result span (result : (Exact.t, Integer_arithmetic.fault) result) =
  match result with
  | Ok n -> Value.Integer n
  | Error (fault : Integer_arithmetic.fault) ->
      let fault : Eval_types.fault =
        match fault with
        | Overflow -> Overflow
        | Divide_by_zero -> Divide_by_zero
      in
      stop_at span (Fault fault)

let arithmetic span (at : Primitive.number) operation a b =
  match at with
  | Integer_number integer ->
      integer_result span
        (Integer_arithmetic.arithmetic integer operation (integer_of span a)
           (integer_of span b))
  | Float_number format ->
      Float
        (Float_arithmetic.arithmetic format operation (float_of span a)
           (float_of span b))

let ring : Primitive.ring -> Infix.arithmetic = function
  | Add -> Add
  | Subtract -> Subtract
  | Multiply -> Multiply

let division : Primitive.division -> Infix.arithmetic = function
  | Floor_divide -> Floor_divide
  | Floor_modulo -> Floor_modulo

(* [ordering] holds of two totally ordered values whose [compare] gave
   [comparison]. *)
let holds_for_comparison (ordering : Infix.ordering) comparison =
  match ordering with
  | Less_than -> comparison < 0
  | Greater_than -> comparison > 0
  | Less_or_equal -> comparison <= 0
  | Greater_or_equal -> comparison >= 0

(* Integers and characters are totally ordered; floats are not, as a NaN
   is unordered with everything (Float_arithmetic.holds). *)
let ordered span ordering (at : Primitive.ordered) a b =
  match at with
  | Ordered_number (Integer_number _) ->
      holds_for_comparison ordering
        (Exact.compare (integer_of span a) (integer_of span b))
  | Ordered_char ->
      holds_for_comparison ordering
        (Source_text.compare_character (char_of span a) (char_of span b))
  | Ordered_number (Float_number format) ->
      Float_arithmetic.holds format ordering (float_of span a)
        (float_of span b)

(* Design 4's operators at the operand type typing decided. *)
let operator_result span (operator : Primitive.operator) arg =
  let a, b = operands span arg in
  match operator with
  | Ring { operation; at } -> arithmetic span at (ring operation) a b
  | Float_divide format ->
      arithmetic span (Float_number format) Float_divide a b
  | Integer_division { operation; at } ->
      arithmetic span (Integer_number at) (division operation) a b
  | Ordering { ordering; at } -> bool (ordered span ordering at a b)
  | Equality { equality = Equal_to; at } -> bool (equal span at a b)
  | Equality { equality = Not_equal_to; at } -> bool (not (equal span at a b))

(* Primitives (design 8, "Primitives"): the value of each, and whether
   build-time evaluation may run it, by total matches over the closed
   set. *)

(* Whether build-time evaluation may run a primitive: it [Runs], or it
   creates, reads or updates [State], the operation named for design 4's
   diagnostic. *)
type build_time = Runs | State of string | No_value

(* Design 8, "What may run": every primitive that [Runs] computes its
   result from its operands alone, or faults, the evaluator's own vector
   primitives included; those over refs and arrays create, read or
   update state, which a top-level value may not hold or depend on
   (design 4, "What a top-level value may not do").  The operations only
   a builder's body reaches have [No_value]: the reference semantics has
   no array with an element that holds no value yet, so applying one,
   at build time or at run time, is a defect of the compiler. *)
let at_build_time : Primitive.t -> build_time = function
  | Overloaded (Operator _ | Negate _ | Absolute _) -> Runs
  | Named
      ( Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _
      | Convert _ | Char_to_u8 | U8_to_char | Bounds_fault | Unreachable_fault
      | Float_equal _ | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ | Vector_from_list
      | Vector_tabulate | Vector_sub | Vector_length ) ->
      Runs
  | Named Deref -> State "reading a ref"
  | Named Assign -> State "updating a ref"
  | Named (Array_make | Array_from_list | Array_tabulate) ->
      State "creating an array"
  | Named Array_sub -> State "reading an array"
  | Named Array_update -> State "updating an array"
  | Named Array_length -> State "reading an array's length"
  | Named (Array_zeroed | Freeze) -> No_value

(* [~] or [abs] at its number type: the integer operation, which may
   fault, or the float one, a bit operation on the pattern. *)
let sign_operation span (at : Primitive.number) arg integer_operation
    float_operation =
  match at with
  | Integer_number integer ->
      integer_result span (integer_operation integer (integer_of span arg))
  | Float_number format ->
      Value.Float (float_operation format (float_of span arg))

let overload_result span (overload : Primitive.overload) arg =
  match overload with
  | Operator operator -> operator_result span operator arg
  | Negate at ->
      sign_operation span at arg Integer_arithmetic.negate
        Float_arithmetic.negate
  | Absolute at ->
      sign_operation span at arg Integer_arithmetic.absolute
        Float_arithmetic.absolute

let integer_pair span arg =
  let a, b = operands span arg in
  (integer_of span a, integer_of span b)

let option_value run (content : Value.t option) : Value.t =
  match content with
  | Some value ->
      Constructed
        { con = Constructor.some; arg = Some value; stamp = stamp run }
  | None -> none

(* Design 4's conversion naming rule: a value that does not fit the
   target type faults with [Overflow], is [NONE], or keeps its low
   bits. *)
let conversion run span (into : Types.integer) (misfit : Primitive.misfit) n =
  let fits = Integer_arithmetic.fits into n in
  match misfit with
  | Fault_overflow ->
      if fits then Value.Integer n else stop_at span (Fault Overflow)
  | None_option -> option_value run (if fits then Some (Integer n) else None)
  | Keep_low_bits -> Integer (Integer_arithmetic.truncate into n)

(* A named primitive's value.  [apply f x] applies a function value, for
   the primitives that take a function, [Vector.tabulate] and
   [Array.tabulate]; a primitive
   over elements takes a step per element ([checked_length]). *)
let named_result run ~apply span (named : Primitive.named) arg : Value.t =
  match named with
  | Quotient at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.quotient at a b)
  | Remainder at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.remainder at a b)
  | Bitwise { operation; at } ->
      let a, b = integer_pair span arg in
      Integer (Integer_arithmetic.bitwise at operation a b)
  | Complement at ->
      Integer (Integer_arithmetic.complement at (integer_of span arg))
  | Shift { shift; at } ->
      let a, count = integer_pair span arg in
      Integer (Integer_arithmetic.shift at shift a count)
  | Convert { into; misfit; from = _ } ->
      conversion run span into misfit (integer_of span arg)
  | Char_to_u8 ->
      Integer (Exact.of_int (Source_text.ordinal (char_of span arg)))
  | U8_to_char -> (
      match
        Option.bind
          (Exact.to_small_int (integer_of span arg))
          Source_text.of_ordinal
      with
      | Some c -> Char c
      | None -> Internal_error.at span "Eval: a u8 outside 0 to 255")
  | Bounds_fault -> stop_at span (Fault Bounds)
  | Unreachable_fault -> stop_at span (Fault Unreachable)
  | Deref -> (cell_of span arg).contents
  | Assign ->
      let target, value = operands span arg in
      (cell_of span target).contents <- value;
      unit
  | Array_make ->
      let length, initial = operands span arg in
      Array { slots = Array.make (checked_length run span length) initial }
  | Array_from_list ->
      charge run span (list_length span arg);
      Array { slots = Array.of_list (list_elements span arg) }
  | Array_tabulate ->
      let length, f = operands span arg in
      let length = checked_length run span length in
      let element i = apply f (Value.Integer (Exact.of_int i)) in
      Array { slots = Array.init length element }
  | Array_sub ->
      let array, index = operands span arg in
      let slots = slots_of span array in
      slots.(checked_index span ~length:(Array.length slots) index)
  | Array_update -> (
      match Iarray.to_list (record_fields span arg) with
      | [ array; index; value ] ->
          let slots = slots_of span array in
          let at = checked_index span ~length:(Array.length slots) index in
          slots.(at) <- value;
          unit
      | _ -> not_a span "a triple")
  | Array_length -> Integer (Exact.of_int (Array.length (slots_of span arg)))
  | Array_zeroed | Freeze ->
      Internal_error.at span "Eval: a body-only primitive past primitive_result"
  | Vector_from_list ->
      charge run span (list_length span arg);
      let elements = Iarray.of_list (list_elements span arg) in
      Vector { elements; stamp = stamp run }
  | Vector_tabulate ->
      let length, f = operands span arg in
      let length = checked_length run span length in
      let elements =
        Iarray.init length (fun i -> apply f (Value.Integer (Exact.of_int i)))
      in
      Vector { elements; stamp = stamp run }
  | Vector_sub ->
      let vector, index = operands span arg in
      let elements = elements_of span vector in
      Iarray.get elements
        (checked_index span ~length:(Iarray.length elements) index)
  | Vector_length ->
      Integer (Exact.of_int (Iarray.length (elements_of span arg)))
  | Float_equal format ->
      let a, b = operands span arg in
      bool
        (Float_arithmetic.equal format (float_of span a) (float_of span b))
  | Float_to_bits format ->
      let pattern = float_at span format arg in
      Integer (Exact.of_unsigned_int64 (Float_pattern.bits pattern))
  | Float_of_bits format ->
      Float
        (Float_pattern.of_bits format (Exact.low_bits (integer_of span arg)))
  | Float_convert { from; into } ->
      Float (Float_arithmetic.convert ~from ~into (float_of span arg))
  | Integer_to_float { into; from = _ } ->
      Float (Float_rounding.of_integer into (integer_of span arg))
  | Float_to_integer { from; into; rounding } -> (
      (* Design 4: a NaN, an infinity and a value that does not fit all
         fault with [Overflow]. *)
      match Float_rounding.to_integer rounding (float_at span from arg) with
      | Some n when Integer_arithmetic.fits into n -> Integer n
      | Some _ | None -> stop_at span (Fault Overflow))

let primitive_result run ~apply span (primitive : Primitive.t) arg =
  (match at_build_time primitive with
  | State operation when run.build_time ->
      stop_at span (Unsupported (State_at_build_time operation))
  | No_value ->
      Internal_error.at span
        "Eval: a body-only primitive applied; the evaluator computes a \
         builder itself and runs no body"
  | Runs | State _ -> ());
  match primitive with
  | Overloaded overload -> overload_result span overload arg
  | Named named -> named_result run ~apply span named arg

(* Patterns: [matches pat value scope] is [scope] with the binders of [pat]
   bound, when [value] matches it. *)

(* A literal pattern matches the value its literal denotes. *)
let same_literal span (denoted : Value.t) value =
  match denoted with
  | Integer n -> Exact.equal n (integer_of span value)
  | Char c -> Source_text.compare_character c (char_of span value) = 0
  | String s -> Source_text.compare s (string_of span value) = 0
  | Float _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a span "a literal"

let literal_matches (pat : Typed_tree.pat) literal value =
  same_literal pat.span (literal_value literal) value

(* A literal pattern counts its own step and, for a string, one more for
   each byte the comparison may read. *)
let literal_work (literal : Typed_tree.literal) =
  match literal with
  | String_value s -> Source_text.length s
  | Integer_value _ | Float_value _ | Char_value _ -> 0

(* Each pattern node matched counts a step. *)
let rec matches run (pat : Typed_tree.pat) (value : Value.t) scope =
  charge run pat.span 1;
  match pat.desc with
  | Pat_wildcard -> Some scope
  | Pat_bind var -> Some (Binder_map.add var value scope)
  | Pat_as { var; pat = inner } ->
      matches run inner value (Binder_map.add var value scope)
  | Pat_literal literal ->
      charge run pat.span (literal_work literal);
      if literal_matches pat literal value then Some scope else None
  | Pat_con { con; arg } -> constructor_matches run pat con arg value scope
  | Pat_tuple pats ->
      components_match run pat.span pats (record_fields pat.span value) 0 scope
  | Pat_record fields ->
      fields_match run pat.span fields (record_fields pat.span value) scope
  | Pat_list pats -> list_matches run pat.span pats value scope

and constructor_matches run pat con arg value scope =
  match (value : Value.t) with
  | Constructed { con = found; arg = found_arg; _ } ->
      if Constructor.equal con found then
        argument_matches run pat arg found_arg scope
      else None
  (* [ref p] matches what the cell holds now; [ref] is its type's one
     constructor, so the pattern is irrefutable but for [p]. *)
  | Ref cell when Constructor.equal con Constructor.ref_cell ->
      argument_matches run pat arg (Some cell.contents) scope
  | Integer _ | Float _ | Char _ | String _ | Record _
  | Ref _ | Array _ | Vector _ | Function _ ->
      not_a pat.span "constructed"

and argument_matches run pat arg found scope =
  match (arg, found) with
  | None, None -> Some scope
  | Some arg_pat, Some value -> matches run arg_pat value scope
  | None, Some _ | Some _, None ->
      Internal_error.at pat.span "Eval: a constructor with another argument"

(* A tuple pattern's components from [position] on. *)
and components_match run span pats fields position scope =
  match pats with
  | [] -> Some scope
  | pat :: rest ->
      Option.bind (matches run pat (field span fields position) scope)
        (fun scope ->
          components_match run span rest fields (position + 1) scope)

and fields_match run span
    (pats : (Typed_tree.position, Typed_tree.pat) Typed_tree.field list) fields
    scope =
  match pats with
  | [] -> Some scope
  | { label = position; value = pat } :: rest ->
      Option.bind
        (matches run pat (field span fields position) scope)
        (fields_match run span rest fields)

and list_matches run span pats value scope =
  match (pats, list_cell span value) with
  | [], Nil_cell -> Some scope
  | pat :: rest, Cons_cell { head; tail } ->
      Option.bind (matches run pat head scope) (fun scope ->
          list_matches run span rest tail scope)
  | [], Cons_cell _ | _ :: _, Nil_cell -> None

let rec params_match run span (params : Typed_tree.pat list) arguments scope =
  match (params, arguments) with
  | [], [] -> Some scope
  | pat :: params_rest, argument :: arguments_rest ->
      Option.bind (matches run pat argument scope) (fun scope ->
          params_match run span params_rest arguments_rest scope)
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "Eval: a clause with another number of parameters"

let lookup span var scope =
  match Binder_map.find_opt var scope with
  | Some value -> value
  | None -> Internal_error.at span "Eval: a variable bound nowhere"

let find_function span name (group : Typed_tree.function_binding list) =
  match
    List.find_opt
      (fun (f : Typed_tree.function_binding) -> Value_var.equal f.var name)
      group
  with
  | Some binding -> binding
  | None -> Internal_error.at span "Eval: a function missing from its group"

(* How many curried arguments a function of a group takes: its clauses'
   parameters, the same in every clause. *)
let arity span (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | clause :: _ -> List.length clause.desc.params
  | [] -> Internal_error.at span "Eval: a function without a clause"

(* A [fun] group's functions bound in the scope around it; each, when
   applied, binds the group again, which makes them recursive.  It counts
   one step for each function it binds. *)
let group_scope run span (group : Typed_tree.function_binding list) env =
  charge run span (List.length group);
  List.fold_left
    (fun scope (f : Typed_tree.function_binding) ->
      Binder_map.add
        f.var
        (Value.Function
           { func = Recursive { group; env; name = f.var; supplied = [] };
             stamp = stamp run })
        scope)
    env
    group

(* The walk: SML's dynamic semantics, one function per construct.  Each
   expression evaluated counts one step. *)

let rec evaluate run depth env (exp : Typed_tree.exp) : Value.t =
  if depth > max_depth then stop_at exp.span Too_deep;
  charge run exp.span 1;
  match exp.desc with
  | Literal literal -> literal_value literal
  | Var var -> lookup exp.span var env
  | Con con -> constructor_value run con
  | Operation primitive ->
      Function { func = Primitive_function primitive; stamp = stamp run }
  | Tuple exps -> tuple (evaluated run depth env exps)
  | Select { label = position; record } ->
      let fields =
        record_fields exp.span (evaluate run (depth + 1) env record)
      in
      field exp.span fields position
  | Record fields -> record_value run depth env fields
  | Sequence exps -> sequence run depth env exps
  | List exps -> list_value run (evaluated run depth env exps)
  | Let { decs; body } ->
      evaluate run depth (declarations run depth env decs) body
  | Apply { func; arg } -> application run depth env exp.span func arg
  | Andalso { left; right } -> conjunction run depth env left right
  | Orelse { left; right } -> disjunction run depth env left right
  | If { condition; consequent; alternative } ->
      conditional run depth env condition consequent alternative
  | While { condition; body } -> loop run depth env condition body
  | Case { subject; rules; written = _ } ->
      let value = evaluate run (depth + 1) env subject in
      choose_rule run depth env exp.span rules value
  | Fn rules -> Function { func = Closure { rules; env }; stamp = stamp run }

and constructor_value run (con : Constructor.t) : Value.t =
  if con.has_argument then
    Function { func = Constructor_function con; stamp = stamp run }
  else Constructed { con; arg = None; stamp = stamp run }

(* Each expression, left to right, by a loop. *)
and evaluated run depth env exps =
  let rec gather (exps : Typed_tree.exp list) values =
    match exps with
    | [] -> List.rev values
    | exp :: rest -> gather rest (evaluate run (depth + 1) env exp :: values)
  in
  gather exps []

(* The fields in source order, which is the order of evaluation, each
   placed at its position.  A record expression has every field of its
   type, so the positions are [0] to [n - 1], each once (Decide). *)
and record_value run depth env fields =
  let slots = Array.make (List.length fields) unit in
  List.iter
    (fun ({ label = position; value = exp } :
           (Typed_tree.position, Typed_tree.exp) Typed_tree.field) ->
      slots.(position) <- evaluate run (depth + 1) env exp)
    fields;
  Record (Iarray.of_array slots)

and sequence run depth env exps =
  match exps with
  | [] -> Internal_error.unlocated "Eval: an empty sequence"
  | [ last ] -> evaluate run depth env last
  | exp :: rest ->
      let _ : Value.t = evaluate run (depth + 1) env exp in
      sequence run depth env rest

(* SML evaluates the function before its argument. *)
and application run depth env span func arg =
  let func_value = evaluate run (depth + 1) env func in
  let arg_value = evaluate run (depth + 1) env arg in
  match func_value with
  | Function { func; _ } -> apply_function run depth span func arg_value
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ ->
      not_a span "a function"

and conjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then
    evaluate run depth env right
  else bool false

and disjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then bool true
  else evaluate run depth env right

and conditional run depth env condition consequent alternative =
  if truth condition.span (evaluate run (depth + 1) env condition) then
    evaluate run depth env consequent
  else evaluate run depth env alternative

and loop run depth env condition body =
  if truth condition.span (evaluate run (depth + 1) env condition) then begin
    let _ : Value.t = evaluate run (depth + 1) env body in
    loop run depth env condition body
  end
  else unit

and apply_function run depth span (func : Value.func) arg =
  match func with
  | Closure { rules; env } -> choose_rule run depth env span rules arg
  | Recursive { group; env; name; supplied } ->
      apply_recursive run depth span ~group ~env ~name ~supplied arg
  | Constructor_function con -> construct run span con arg
  | Primitive_function primitive ->
      (* A function a primitive applies (Vector.tabulate's) waits for its
         result, so it is evaluated one deeper. *)
      let apply (func : Value.t) arg =
        match func with
        | Function { func; _ } -> apply_function run (depth + 1) span func arg
        | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
        | Ref _ | Array _ | Vector _ ->
            not_a span "a function"
      in
      primitive_result run ~apply span primitive arg

(* [ref v] creates a new cell, which build-time evaluation refuses
   (design 8, "What may run"); every other constructor builds a value. *)
and construct run span con arg : Value.t =
  if Constructor.equal con Constructor.ref_cell then begin
    if run.build_time then
      stop_at span (Unsupported (State_at_build_time "creating a ref"));
    Ref { contents = arg }
  end
  else Constructed { con; arg = Some arg; stamp = stamp run }

(* A curried function collects its arguments, one step for each held and
   for each function of its group it looks through; with the last, its
   clauses are matched against all of them, in its group bound again. *)
and apply_recursive run depth span ~group ~env ~name ~supplied arg =
  charge run span (List.length supplied + List.length group);
  let binding = find_function span name group in
  let arity = arity span binding in
  charge run span arity;
  let arguments = supplied @ [ arg ] in
  if List.length arguments < arity then
    Function
      { func = Recursive { group; env; name; supplied = arguments };
        stamp = stamp run }
  else
    choose_clause
      run
      depth
      (group_scope run span group env)
      span
      binding.clauses
      arguments

(* The first rule whose pattern matches, and then whose guard holds, wins:
   a guard runs only once its pattern has matched. *)
and choose_rule run depth env span (rules : Typed_tree.rule list) value =
  match rules with
  | [] -> Internal_error.at span "Eval: a value no rule matches"
  | rule :: rest -> (
      match matches run rule.pat value env with
      | Some scope when guard_holds run depth scope rule.guard ->
          evaluate run depth scope rule.body
      | Some _ | None -> choose_rule run depth env span rest value)

and guard_holds run depth scope (guard : Typed_tree.exp option) =
  match guard with
  | None -> true
  | Some guard -> truth guard.span (evaluate run (depth + 1) scope guard)

and choose_clause run depth env span clauses arguments =
  match clauses with
  | [] -> Internal_error.at span "Eval: arguments no clause matches"
  | (clause : Typed_tree.clause Ast.node) :: rest -> (
      match params_match run clause.span clause.desc.params arguments env with
      | Some scope when guard_holds run depth scope clause.desc.clause_guard ->
          evaluate run depth scope clause.desc.clause_body
      | Some _ | None -> choose_clause run depth env span rest arguments)

and declarations run depth env decs =
  List.fold_left (declaration run depth) env decs

(* Each declaration counts one step, and a [fun] group one for each of
   its functions. *)
and declaration run depth env (dec : Typed_tree.dec) =
  charge run dec.span 1;
  match dec.desc with
  | Val bindings -> value_bindings run depth env bindings
  | Fun { functions; _ } -> group_scope run dec.span functions env
  | Datatype _ -> env
  | Local { hidden; visible } ->
      declarations run depth (declarations run depth env hidden) visible

(* [val p1 = e1 and p2 = e2]: each definition in the scope before the
   declaration, left to right, its pattern bound in the scope after. *)
and value_bindings run depth env bindings =
  List.fold_left (bind_value run depth env) env bindings

and bind_value run depth env scope (binding : Typed_tree.val_binding) =
  let value = evaluate run (depth + 1) env binding.definition in
  match matches run binding.pattern value scope with
  | Some bound -> bound
  | None ->
      Internal_error.at binding.pattern.span "Eval: a val pattern that fails"

(* The entry. *)

(* What the top-level declarations bound: the scope they leave, which
   holds every binder of the top level and nothing else (a [let]'s
   binders and a function's parameters live in scopes of their own),
   hidden parts of [local]s included, in the map's order. *)
let bound scope =
  List.map
    (fun (var, value) : binding -> { var; value })
    (Binder_map.bindings scope)

let rec top_level run env decs : outcome =
  match decs with
  | [] ->
      { bindings = bound env; stopped = None; steps = steps run; entry = None }
  | (dec : Typed_tree.dec) :: rest -> (
      match declaration run 0 env dec with
      | exception Stop_at { stop; at } ->
          { bindings = bound env;
            stopped = Some { stop; at; declaration = dec.span };
            steps = steps run;
            entry = None }
      | scope -> top_level run scope rest)

(* [entry ()] as the program runs it, on its own budget of [step_bound]
   steps, stopping at the binder's span when what it names is not a
   function. *)
let run_entry stamps step_bound ({ var; value } : binding) =
  let span = Value_var.span var in
  let run = start ~build_time:false stamps step_bound in
  match value with
  | Function { func; _ } -> (
      match apply_function run 0 span func unit with
      | result -> Ok result
      | exception Stop_at { stop; at } ->
          Error ({ stop; at; declaration = span } : stopped))
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ ->
      not_a span "a function"

let program ?(step_bound = step_bound) ?entry typed =
  let stamps = { next_stamp = first_drawn_stamp } in
  let outcome =
    top_level (start ~build_time:true stamps step_bound) Binder_map.empty typed
  in
  match (entry, outcome.stopped) with
  | None, _ | Some _, Some _ -> outcome
  | Some var, None -> (
      match
        List.find_opt
          (fun (binding : binding) -> Value_var.equal binding.var var)
          outcome.bindings
      with
      | Some binding ->
          { outcome with entry = Some (run_entry stamps step_bound binding) }
      | None ->
          invalid_arg
            ("Eval.program: the entry " ^ Value_var.name var
           ^ " is not a top-level binder"))

(* Text. *)

(* Design 4's replacement for an operation on state, "What a top-level
   value may not do". *)
let state_replacement =
  " (create the state in the process that uses it; for a table, a vector \
   built by Vector.tabulate or Vector.fromList)"

(* Only the creation of a ref or an array stops build-time evaluation in
   practice: no ref or array exists there for another operation to
   reach, and its operand is evaluated, and refused, first. *)
let describe_unsupported (unsupported : unsupported) =
  match unsupported with
  | State_at_build_time operation ->
      operation ^ ", which build-time evaluation may not run"
      ^ state_replacement

let describe_stop ({ stop; at; declaration } : stopped) =
  let why =
    match stop with
    | Fault fault -> "fault " ^ Core_print.fault_name fault
    | Unsupported unsupported ->
        "unsupported: " ^ describe_unsupported unsupported
    | Too_deep ->
        Printf.sprintf "more than %d evaluations open at once" max_depth
    | Step_bound bound ->
        Printf.sprintf
          "more than %d steps, the build-time step bound of all top-level \
           values together (do less work at build time, or compute the \
           value in the process)"
          bound
  in
  Printf.sprintf
    "%s at %s, in the declaration at %s"
    why
    (Span.describe at)
    (Span.describe declaration)
