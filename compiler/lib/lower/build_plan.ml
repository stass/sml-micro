(* Build_plan: the checks of a build (see the interface).

   One walk over the fields in order, [checked], keeps where the next
   field starts: a sum computed so far in checked [int] arithmetic and the
   constant widths after it, not added yet.  An end beyond [int] is the
   Overflow of an addition, which may be made later than its field as long
   as no check that faults with Bounds comes before it: [settled] makes it
   there.  Entry point: [plan]. *)

type term =
  | Integer of {
      value : Core_ir.operand;
      at : Types.integer;
      field : Types.integer_form;
      endian : Ast.endian;
    }
  | Run of {
      run : Ast.run;
      size : Core_ir.operand option;
      max : int option;
      view : (Core_ir.operand * Core_ir.operand * Core_ir.operand) option;
    }

type field = { term : term; term_span : Span.t; format_span : Span.t }

type cx = { names : Core_name.supply; builder : Bit_code.builder }

let unchecked cx = Bit_code.unchecked cx.names
let int_constant = Bit_code.int_constant I32
let greatest_int = (1 lsl 31) - 1

(* The bits a size of [run] counts in. *)
let unit_bits : Ast.run -> int = function Bytes_run -> 8 | Bits_run | Pad_run -> 1

let arithmetic cx span operation left right =
  Bit_code.arithmetic (unchecked cx) cx.builder span I32 operation left right

(* Ends the process with [fault] where [condition] is false. *)
let require cx span (fault : Core_ir.fault) condition =
  let rule value bindings : Core_ir.rule =
    { patterns = [ Pat_constant (Bool value) ]; guard = None; body = { bindings; result = [] } }
  in
  let failed : Core_ir.binding = { defined = []; computation = Fault fault; span } in
  let computation : Core_ir.computation =
    Match { subjects = [ condition ]; rules = [ rule true []; rule false [ failed ] ] }
  in
  Bit_code.append cx.builder [ { defined = []; computation; span } ]

let require_order cx span ordering left right =
  require cx span Bounds (Bit_code.ordering (unchecked cx) cx.builder span I32 ordering left right)

(* Where a field starts: [constant] bits, an [int], after [computed]. *)
type place = { computed : Core_ir.operand option; constant : int }

(* The walk before a field: its [start], and its place in its byte, the
   [phase], where the widths before it fix it. *)
type state = { start : place; phase : int option }

type width = Constant_width of int | Computed_width of Core_ir.operand

(* [state] with its start summed, so that it fits [int], and the sum. *)
let summed cx span state =
  match state.start with
  | { computed = None; constant } -> (state, int_constant constant)
  | { computed = Some sum; constant = 0 } -> (state, sum)
  | { computed = Some sum; constant } ->
      let sum = arithmetic cx span Add sum (int_constant constant) in
      ({ state with start = { computed = Some sum; constant = 0 } }, sum)

(* [state] before a check that faults with Bounds: every end so far is
   known to fit [int]. *)
let settled cx span state = fst (summed cx span state)

(* The start after a field of [width] that starts at [start]. *)
let after cx span start width =
  let add bits =
    match start.computed with
    | None -> { start with computed = Some bits }
    | Some sum -> { start with computed = Some (arithmetic cx span Add sum bits) }
  in
  match width with
  | Constant_width width when start.constant + width <= greatest_int ->
      { start with constant = start.constant + width }
  | Constant_width width -> add (int_constant width)
  | Computed_width bits -> add bits

let phase_after phase = function
  | Constant_width width -> Option.map (fun phase -> (phase + width) mod 8) phase
  | Computed_width _ -> None

(* [state] where the start is a whole number of bytes. *)
let on_a_byte cx span state =
  match state.phase with
  | Some 0 -> state
  | Some _ ->
      let state = settled cx span state in
      require cx span Bounds (Constant (Bool false));
      state
  | None ->
      let state, start = summed cx span state in
      let phase = Bit_code.bitwise (unchecked cx) cx.builder span I32 And start (int_constant 7) in
      require cx span Bounds
        (Bit_code.equality (unchecked cx) cx.builder span I32 Equal_to phase (int_constant 0));
      { state with phase = Some 0 }

(* Integers *)

(* Whether a value of type [at] is a value of [field] whatever the program
   computes: a constant the field holds, or any value of a type whose
   values it all holds. *)
let always_fits (value : Core_ir.operand) at field =
  match value with
  | Constant (Integer { value; integer = _ }) -> Integer_arithmetic.form_fits field value
  | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ ->
      Integer_arithmetic.form_holds ~source:(Types.integer_form at) ~target:field

(* [state] after an integer field, its start and its value checked. *)
let checked_integer cx state ~term_span ~format_span value at (field : Types.integer_form) endian =
  let state =
    match (endian : Ast.endian) with
    | Little_endian -> on_a_byte cx format_span state
    | Big_endian -> state
  in
  if not (always_fits value at field) then
    Bit_code.append cx.builder
      [ { defined = []; computation = Check_field { at; field; operand = value }; span = term_span } ];
  let width = Constant_width field.bits in
  { start = after cx format_span state.start width; phase = phase_after state.phase width }

(* Runs *)

(* The width of a run whose size is the constant [size], where it passes
   its check and is an [int]. *)
let constant_width run ~max size =
  let within = match max with Some max -> size <= max | None -> true in
  let width = unit_bits run * size in
  if size >= 0 && within && width <= greatest_int then Some width else None

(* The size check: neither negative nor above [max]. *)
let checked_size cx span state ~max size =
  let state = settled cx span state in
  require_order cx span Greater_or_equal size (int_constant 0);
  Option.iter (fun max -> require_order cx span Less_or_equal size (int_constant max)) max;
  state

(* [state] after a [run] of [size], its size, start, end and operand's
   length checked, and its width in bits.  A size in bytes is multiplied
   after the first two, since the Overflow of an end beyond [int] comes
   after them. *)
let checked_sized cx state ~term_span ~format_span (run : Ast.run) ~max size length =
  let constant = Option.bind (Core_ir.constant_integer size) (constant_width run ~max) in
  let state =
    match constant with
    | Some _ -> state
    | None -> checked_size cx format_span state ~max size
  in
  let state =
    match run with
    | Bytes_run -> on_a_byte cx format_span state
    | Bits_run | Pad_run -> state
  in
  let width, bits =
    match (constant, run) with
    | Some width, _ -> (Constant_width width, int_constant width)
    | None, Bytes_run ->
        let bits = arithmetic cx format_span Multiply size (int_constant 8) in
        (Computed_width bits, bits)
    | None, (Bits_run | Pad_run) -> (Computed_width size, size)
  in
  let next = { state with start = after cx format_span state.start width } in
  match length with
  | None -> (next, width, bits)
  | Some length ->
      let next = settled cx format_span next in
      require cx term_span Bounds
        (Bit_code.equality (unchecked cx) cx.builder term_span I32 Equal_to length bits);
      (next, width, bits)

(* [state] after a run, and what the build writes for it. *)
let checked_run cx state ~term_span ~format_span (run : Ast.run) ~max size view =
  let state, width, (written : Core_ir.build_field) =
    match (size, view) with
    | Some size, Some (owner, offset, length) ->
        let state, width, _ =
          checked_sized cx state ~term_span ~format_span run ~max size (Some length)
        in
        (state, width, Copied { owner; offset; length })
    | Some size, None ->
        let state, width, bits = checked_sized cx state ~term_span ~format_span run ~max size None in
        (state, width, Zeros bits)
    | None, Some (owner, offset, length) ->
        let state =
          match run with
          | Bytes_run -> on_a_byte cx format_span state
          | Bits_run | Pad_run -> state
        in
        let width = Computed_width length in
        ( { state with start = after cx format_span state.start width },
          width,
          Copied { owner; offset; length } )
    | None, None -> Internal_error.at format_span "a pad of no size"
  in
  let phase =
    match run with
    | Bytes_run -> state.phase
    | Bits_run | Pad_run -> phase_after state.phase width
  in
  ({ state with phase }, written)

(* Fields *)

(* What a build writes for an integer field, once every check is made: the
   value, its low bytes in reverse order where the field is little endian. *)
let written_integer cx span value at (field : Types.integer_form) endian : Core_ir.build_field =
  let value =
    match (endian : Ast.endian) with
    | Little_endian when field.bits > 8 ->
        let word = Core_ir.window_integer field.bits in
        let low = Bit_code.low_bits (unchecked cx) cx.builder span ~from:at ~into:word value in
        Bit_code.reverse_bytes (unchecked cx) cx.builder span word ~count:(field.bits / 8) low
    | Big_endian | Little_endian -> value
  in
  Integer_bits { value; width = field.bits }

(* [state] after [field], whose checks are made, and what gives its write
   once those of every field are. *)
let checked cx state { term; term_span; format_span } =
  match term with
  | Integer { value; at; field; endian } ->
      ( checked_integer cx state ~term_span ~format_span value at field endian,
        fun () -> written_integer cx term_span value at field endian )
  | Run { run; size; max; view } ->
      let state, written = checked_run cx state ~term_span ~format_span run ~max size view in
      (state, fun () -> written)

let plan names ~span fields =
  let bindings, (length, fields) =
    Bit_code.built (fun builder ->
        let cx = { names; builder } in
        let first = { start = { computed = None; constant = 0 }; phase = Some 0 } in
        let state, writes = List.fold_left_map (checked cx) first fields in
        let _, length = summed cx span state in
        (length, List.map (fun write -> write ()) writes))
  in
  (bindings, length, fields)

let constant_size ~constant size =
  if List.for_all (fun var -> Option.is_some (constant var)) (Bit_size.names size) then
    Result.to_option (Bit_size.value (fun var -> Option.get (constant var)) size)
  else None
