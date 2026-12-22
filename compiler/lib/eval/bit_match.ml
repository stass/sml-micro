open Bit_pattern

type reason = Types.parse_reason = Literal | Length | Alignment

type outcome =
  | Done of { used : int; scope : Value.env }
  | Need of int
  | Bad of { reason : reason; offset : int }

let internal (field : field) what =
  Internal_error.at field.format_span ("Bit_match: " ^ what)

let integer_of field (value : Value.t) =
  match value with
  | Integer n -> n
  | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _ | Array _
  | Vector _ | Function _ | Region _ | Bit_string _ ->
      internal field "a pin or size names a value that is not an integer"

(* --- Reading the value *)

let power_of_two n = Exact.shift_left (Exact.of_int 1) n

(* The [count] bits of [value] from [at], most significant first, as an
   unsigned number. *)
let unsigned_bits value ~at ~count =
  let rec from i acc =
    if i = count then acc
    else
      from (i + 1)
        (Exact.add
           (Exact.shift_left acc 1)
           (Exact.of_int (Bit_string.bit value (at + i))))
  in
  from 0 Exact.zero

(* An integer field's value: in big endian its bits most significant
   first; in little endian its bytes, the first least significant; signed
   in two's complement. *)
let integer_value value ~at ~width ~signed ~(endian : Ast.endian) =
  let raw =
    match endian with
    | Big_endian -> unsigned_bits value ~at ~count:width
    | Little_endian ->
        let rec bytes_from k acc =
          if k < 0 then acc
          else
            bytes_from (k - 1)
              (Exact.add
                 (Exact.shift_left acc 8)
                 (unsigned_bits value ~at:(at + (8 * k)) ~count:8))
        in
        if width mod 8 <> 0 then
          invalid_arg "Bit_match: little endian of a width not whole bytes"
        else bytes_from ((width / 8) - 1) Exact.zero
  in
  if signed && Exact.compare raw (power_of_two (width - 1)) >= 0 then
    Exact.subtract raw (power_of_two width)
  else raw

let required_value scope field = function
  | Bit_literal { negative; magnitude } ->
      let n = Exact.of_unsigned_int64 magnitude in
      Some (if negative then Exact.negate n else n)
  | Bit_pin var -> (
      match Binder_map.find_opt var scope with
      | Some value -> Some (integer_of field value)
      | None -> internal field "a pin names no value in scope")
  | Bit_bind _ | Bit_skip -> None

(* --- Sizes *)

(* An [int] value is a host [int]: the evaluator runs on 64-bit hosts. *)
let size scope ~at size =
  let name var =
    match Binder_map.find_opt var scope with
    | Some (Value.Integer n) -> n
    | Some
        ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
        | Array _ | Vector _ | Function _ | Region _ | Bit_string _ )
    | None ->
        Internal_error.at at "Bit_match: a size names no integer in scope"
  in
  match Bit_size.value name size with
  | Ok n -> (
      match Exact.to_small_int n with
      | Some n -> Ok n
      | None -> Internal_error.at at "Bit_match: an int beyond the host's")
  | Error Overflow -> Error Integer_arithmetic.Overflow
  | Error Divide_by_zero -> Error Integer_arithmetic.Divide_by_zero
  | Error Literal_beyond_int ->
      Internal_error.at at "Bit_match: a size literal beyond int"

(* --- The order rule *)

(* The state of one reading of a value: the layout and its schedule, the
   value and the region it lives in, each field's width in bits once it is
   known, and the scope with the binders taken so far. *)
type cx = {
  layout : field array;
  schedule : Bit_layout_check.schedule;
  value : Bit_string.t;
  home : Value.origin;
  widths : int option array;
  mutable scope : Value.env;
}

let width cx j =
  match cx.widths.(j) with
  | Some width -> width
  | None -> internal cx.layout.(j) "a field's width read before its size"

let start cx j =
  List.fold_left ( + ) 0 (List.init j (width cx))

let field_end cx j = start cx j + width cx j

(* Where field [j] starts modulo a byte: the widths of the fields before
   it but [bytes] fields, which hold whole bytes. *)
let phase cx j =
  let moved i =
    match cx.layout.(i).format with
    | Bit_run { run = Bytes_run; _ } -> 0
    | Bit_run { run = Bits_run | Pad_run; _ } | Bit_integer _ -> width cx i
  in
  List.fold_left ( + ) 0 (List.init j moved) mod 8

(* Makes the size, start or end check of field [j], which falls due at a
   field already taken: [Ok (Some width)] for a size that passes, the
   field's width in bits, [Ok None] for a start or end that passes, [Error
   reason] when it fails. *)
let make cx j (check : Bit_layout_check.check) =
  let field = cx.layout.(j) in
  match check with
  | Size -> (
      match field.format with
      | Bit_run { run; size = Some written; max } -> (
          let unit =
            match run with Bytes_run -> 8 | Bits_run | Pad_run -> 1
          in
          let within n =
            n >= 0 && Option.fold ~none:true ~some:(( <= ) n) max
          in
          match size cx.scope ~at:field.format_span written with
          | Ok n when within n -> Ok (Some (unit * n))
          | Ok _ | Error _ -> Error Length)
      | Bit_run { size = None; _ } | Bit_integer _ ->
          internal field "a size check of a field with no size")
  | Start -> if phase cx j = 0 then Ok None else Error Alignment
  | End ->
      if Integer_arithmetic.fits I32 (Exact.of_int (field_end cx j)) then
        Ok None
      else Error Length
  | Presence | Content -> internal field "a field's own check out of turn"

(* The known extent before field [taking] is taken: the end of the last
   field whose end check is static or fell due at a field already
   taken. *)
let known_extent cx taking =
  let placed (check, (due : Bit_layout_check.due)) =
    match (check, due) with
    | Bit_layout_check.End, Static -> true
    | End, Due_at d -> d < taking
    | (Presence | Content | Size | Start), _ -> false
  in
  List.fold_left max 0
    (List.init (Array.length cx.layout) (fun j ->
         if List.exists placed (Bit_layout_check.checks cx.schedule j)
         then field_end cx j
         else 0))

(* Binds field [j]'s binder, if it has one, to the field's value. *)
let bind cx j ~at =
  let field = cx.layout.(j) in
  match (field.term, field.format) with
  | Bit_bind { var; _ }, Bit_integer { signed; width; endian } ->
      let n = integer_value cx.value ~at ~width ~signed ~endian in
      cx.scope <- Binder_map.add var (Value.Integer n) cx.scope
  | Bit_bind { var; _ }, Bit_run _ ->
      let view = Bit_string.sub cx.value ~at ~length:(width cx j) in
      cx.scope <-
        Binder_map.add var
          (Value.Bit_string { bits = view; home = cx.home })
          cx.scope
  | (Bit_skip | Bit_literal _ | Bit_pin _), _ -> ()

(* The content check of field [j], which is present. *)
let content cx j ~at =
  let field = cx.layout.(j) in
  match required_value cx.scope field field.term with
  | None -> internal field "a content check of a field with no value"
  | Some required -> (
      match field.format with
      | Bit_integer { signed; width; endian } ->
          Exact.equal required
            (integer_value cx.value ~at ~width ~signed ~endian)
      | Bit_run _ -> internal field "a literal or pin on a run of bits")

(* Takes field [j]: its own checks, presence then content, then its
   binding, then every check of a later field due at it.  The first that
   fails is the outcome. *)
let take_field cx j =
  let at = start cx j in
  let length = Bit_string.length cx.value in
  let own, later =
    List.partition
      (fun (field, _) -> field = j)
      (Bit_layout_check.due_at cx.schedule j)
  in
  let own_check (_, (check : Bit_layout_check.check)) =
    match check with
    | Presence ->
        if field_end cx j > length then Some (Need (known_extent cx j - length))
        else None
    | Content ->
        if content cx j ~at then None
        else Some (Bad { reason = Literal; offset = at })
    | Size | Start | End ->
        internal cx.layout.(j) "a check due at its own field"
  in
  let later_check (field, check) =
    match make cx field check with
    | Ok width ->
        Option.iter (fun width -> cx.widths.(field) <- Some width) width;
        None
    | Error reason -> Some (Bad { reason; offset = at })
  in
  match List.find_map own_check own with
  | Some failure -> Some failure
  | None ->
      bind cx j ~at;
      List.find_map later_check later

let parse scope ({ fields; schedule } : Bit_pattern.t) ~home value =
  let layout = Array.of_list fields in
  let count = Array.length layout in
  (* The static widths; typing has made every static check. *)
  let widths = Array.init count (Bit_layout_check.static_width schedule) in
  let cx = { layout; schedule; value; home; widths; scope } in
  let length = Bit_string.length value in
  let rec take j =
    if j = count then
      let used = if count = 0 then 0 else field_end cx (count - 1) in
      Done { used; scope = cx.scope }
    else (
      (* A final unsized field takes the rest of the value. *)
      (match layout.(j).format with
      | Bit_run { size = None; _ } -> widths.(j) <- Some (length - start cx j)
      | Bit_run { size = Some _; _ } | Bit_integer _ -> ());
      match take_field cx j with
      | Some outcome -> outcome
      | None -> take (j + 1))
  in
  take 0

let matches scope pattern ~home value =
  match parse scope pattern ~home value with
  | Done { used; scope } when used = Bit_string.length value -> Some scope
  | Done _ | Need _ | Bad _ -> None
