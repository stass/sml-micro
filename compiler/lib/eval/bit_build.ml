open Typed_tree

type failure = { fault : Isa.fault; at : Span.t option }

type 'refusal outcome =
  | Built of Bit_string.t
  | Refused of 'refusal
  | Faulted of failure

(* A segment once its term and size are evaluated: its format and spans,
   the value its term gave ([None] for a [pad] field's zeros), and, for a
   sized run, the size its expression gave, not yet checked. *)
type evaluated = {
  format : Bit_pattern.format;
  format_span : Span.t;
  operand_span : Span.t;
  value : Value.t option;
  size : int option;
}

(* A field that passed its checks, with the bit it starts at in the value
   and its width in bits. *)
type placed = { field : evaluated; start : int; width : int }

exception Failed of failure

let fail fault at = raise (Failed { fault; at })

let internal (field : evaluated) what =
  Internal_error.at field.operand_span ("Bit_build: " ^ what)

let fault_of : Integer_arithmetic.fault -> Isa.fault = function
  | Overflow -> Overflow
  | Divide_by_zero -> Divide_by_zero

(* --- Evaluate *)

let literal ~negative magnitude =
  let n = Exact.of_unsigned_int64 magnitude in
  Value.Integer (if negative then Exact.negate n else n)

let evaluate ~operand ~scope segments =
  List.map
    (fun (segment : _ build_segment) ->
      let value =
        match segment.operand with
        | Build_operand exp -> Some (operand exp)
        | Build_literal { negative; magnitude } ->
            Some (literal ~negative magnitude)
        | Build_zeros -> None
      in
      let size =
        match segment.field_format with
        | Bit_run { size = Some size; _ } -> (
            match Bit_match.size scope ~at:segment.field_format_span size with
            | Ok n -> Some n
            | Error fault ->
                fail (fault_of fault) (Some segment.field_format_span))
        | Bit_run { size = None; _ } | Bit_integer _ -> None
      in
      {
        format = segment.field_format;
        format_span = segment.field_format_span;
        operand_span = segment.operand_span;
        value;
        size;
      })
    segments

(* --- Check *)

let operand_bits (field : evaluated) =
  match field.value with
  | Some (Bit_string { bits; _ }) -> bits
  | Some
      ( Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ )
  | None ->
      internal field "a run's operand is no bytes or bits"

let integer_operand (field : evaluated) =
  match field.value with
  | Some (Integer n) -> n
  | Some
      ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
      | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ )
  | None ->
      internal field "an integer field's operand"

(* A field's width in bits once its size has passed: an integer's width,
   a sized run's size in its unit, an unsized run's operand's length. *)
let width (field : evaluated) =
  match (field.format, field.size) with
  | Bit_integer { width; _ }, _ -> width
  | Bit_run { run = Bytes_run; _ }, Some n -> 8 * n
  | Bit_run { run = Bits_run | Pad_run; _ }, Some n -> n
  | Bit_run _, None -> Bit_string.length (operand_bits field)

let power_of_two n = Exact.shift_left (Exact.of_int 1) n

let fits_field ~signed ~width n =
  let low, high =
    if signed then
      (Exact.negate (power_of_two (width - 1)), power_of_two (width - 1))
    else (Exact.zero, power_of_two width)
  in
  Exact.compare n low >= 0 && Exact.compare n high < 0

(* The checks of one field that starts at [start], at byte phase [phase]:
   size, start, end, value, the first failure faulting. *)
let check_field (field : evaluated) ~start ~phase =
  let format_at = Some field.format_span in
  (match (field.format, field.size) with
  | Bit_run { max; _ }, Some n ->
      let above_max =
        Option.fold ~none:false ~some:(fun max -> n > max) max
      in
      if n < 0 || above_max then fail Bounds format_at
  | Bit_run _, None | Bit_integer _, _ -> ());
  (match field.format with
  | Bit_integer { endian = Little_endian; _ }
  | Bit_run { run = Bytes_run; _ } ->
      if phase <> 0 then fail Bounds format_at
  | Bit_integer { endian = Big_endian; _ }
  | Bit_run { run = Bits_run | Pad_run; _ } -> ());
  let width = width field in
  if not (Integer_arithmetic.fits I32 (Exact.of_int (start + width))) then
    fail Overflow format_at;
  (match field.format with
  | Bit_integer { signed; width; _ } ->
      if not (fits_field ~signed ~width (integer_operand field)) then
        fail Overflow (Some field.operand_span)
  | Bit_run { size = Some _; _ } ->
      if
        Option.is_some field.value
        && Bit_string.length (operand_bits field) <> width
      then fail Bounds (Some field.operand_span)
  | Bit_run { size = None; _ } -> ());
  { field; start; width }

(* Checks every field in source order, then the value as a whole: each
   field placed after the one before, and the value's length in bits.
   The byte phase moves with every field but a [bytes] field, which holds
   whole bytes. *)
let check ~whole_bytes fields =
  let (length, _), placed =
    List.fold_left_map
      (fun (start, phase) (field : evaluated) ->
        let placed = check_field field ~start ~phase in
        let phase =
          match field.format with
          | Bit_run { run = Bytes_run; _ } -> phase
          | Bit_integer _ | Bit_run { run = Bits_run | Pad_run; _ } ->
              (phase + placed.width) mod 8
        in
        ((start + placed.width, phase), placed))
      (0, 0) fields
  in
  if whole_bytes && length mod 8 <> 0 then fail Bounds None;
  (placed, length)

(* --- Write *)

(* Sets bit [p] of [store], counted from its first byte's most
   significant bit. *)
let set_bit store p =
  let byte = Char.code (Bytes.get store (p / 8)) in
  Bytes.set store (p / 8) (Char.chr (byte lor (0x80 lsr (p mod 8))))

(* Bit [k] of an integer field, counted from the field's first bit: in
   big endian the value's bits most significant first, in little endian
   its bytes least significant first. *)
let integer_bit ~width ~(endian : Ast.endian) bits k =
  let from_low =
    match endian with
    | Big_endian -> width - 1 - k
    | Little_endian -> (8 * (k / 8)) + 7 - (k mod 8)
  in
  Int64.(logand (shift_right_logical bits from_low) 1L) = 1L

let write placed ~length =
  let store = Bytes.make ((length + 7) / 8) '\000' in
  List.iter
    (fun { field; start; width } ->
      match field.format with
      | Bit_integer { endian; _ } ->
          let bits = Exact.low_bits (integer_operand field) in
          for k = 0 to width - 1 do
            if integer_bit ~width ~endian bits k then
              set_bit store (start + k)
          done
      | Bit_run { run = Pad_run; _ } -> ()
      | Bit_run { run = Bytes_run | Bits_run; _ } ->
          let bits = operand_bits field in
          for k = 0 to width - 1 do
            if Bit_string.bit bits k = 1 then set_bit store (start + k)
          done)
    placed;
  Bit_string.view (Bytes.to_string store) ~at:0 ~length

let build ~operand ~scope ~whole_bytes ~reserve segments =
  match check ~whole_bytes (evaluate ~operand ~scope segments) with
  | placed, length -> (
      match reserve length with
      | Ok () -> Built (write placed ~length)
      | Error refusal -> Refused refusal)
  | exception Failed failure -> Faulted failure
