open Typed_tree

type reason = Types.parse_reason = Literal | Length | Alignment

type outcome =
  | Done of { used : int; scope : Value.env }
  | Need of int
  | Bad of { reason : reason; offset : int }

(* The three checks that read sizes, in their order for one field. *)
type check = Size | Start | End

let internal (field : bit_field) what =
  Internal_error.at field.format_span ("Bit_match: " ^ what)

let integer_of field (value : Value.t) =
  match value with
  | Integer n -> n
  | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _ | Array _
  | Vector _ | Function _ | Region _ | Bit_string _ ->
      internal field "a pin or size names a value that is not an integer"

(* --- The layout: which checks each field has and where each falls due *)

let has_check (field : bit_field) check =
  match (check, field.format) with
  | Size, Bit_run { size; _ } -> Option.is_some size
  | Size, Bit_integer _ -> false
  | Start, Bit_integer { endian; _ } -> endian = Little_endian
  | Start, Bit_run { run; _ } -> run = Bytes_run
  | End, Bit_run { size; _ } -> Option.is_some size
  | End, Bit_integer _ -> true

let rec size_names = function
  | Bit_size_literal _ -> []
  | Bit_size_var var -> [ var ]
  | Bit_size_operation { left; right; _ } -> size_names left @ size_names right

(* The field whose binder [var] is, if any: a constant is no field. *)
let binder_field layout var =
  Array.find_index
    (fun (field : bit_field) ->
      match field.term with
      | Bit_bind bound -> Value_var.equal bound.var var
      | Bit_skip | Bit_literal _ | Bit_pin _ -> false)
    layout

(* The fields whose binders field [j]'s size names. *)
let size_reads layout j =
  match layout.(j).format with
  | Bit_run { size = Some size; _ } ->
      List.filter_map (binder_field layout) (size_names size)
  | Bit_run { size = None; _ } | Bit_integer _ -> []

(* Whether field [i]'s size moves the byte phase of the fields after it:
   a [bits] or [pad] field's.  An integer field's width is constant, and a
   [bytes] field holds whole bytes. *)
let size_moves_phase (field : bit_field) =
  match field.format with
  | Bit_run { run = Bits_run | Pad_run; _ } -> true
  | Bit_run { run = Bytes_run; _ } | Bit_integer _ -> false

(* The fields a check of field [j] reads: a size the binders it names; a
   start the sizes of the [bits] and [pad] fields before it; an end every
   size up to and including its own. *)
let reads layout j check =
  let sizes_of keep last =
    List.concat
      (List.init (last + 1) (fun i ->
           if keep layout.(i) then size_reads layout i else []))
  in
  match check with
  | Size -> size_reads layout j
  | Start -> sizes_of size_moves_phase (j - 1)
  | End -> sizes_of (fun _ -> true) j

(* The due field of a check, the last field it reads, or [None] for a
   static check, which reads none. *)
let due layout j check =
  match reads layout j check with
  | [] -> None
  | first :: rest -> Some (List.fold_left max first rest)

(* Every check of the layout with its due field, in the order of the
   fields they belong to and, for one field, size, start, end. *)
let checks layout =
  List.concat
    (List.init (Array.length layout) (fun j ->
         List.filter_map
           (fun check ->
             if has_check layout.(j) check then
               Some (j, check, due layout j check)
             else None)
           [ Size; Start; End ]))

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

(* --- Sizes, computed in [int] *)

let operation : Ast.size_operator -> Infix.arithmetic = function
  | Size_add -> Add
  | Size_sub -> Subtract
  | Size_mul -> Multiply
  | Size_div -> Floor_divide
  | Size_mod -> Floor_modulo

(* A size's value in [int]: [Overflow] when a name's value does not fit
   [int] or an operation overflows, [Divide_by_zero] for a zero divisor;
   the left operand is computed first, and its failure is the size's.  A
   literal fits [int]: typing refuses one that does not. *)
let rec size_value scope ~at :
    _ -> (Exact.t, Integer_arithmetic.fault) result = function
  | Bit_size_literal n -> Ok (Exact.of_int n)
  | Bit_size_var var -> (
      match Binder_map.find_opt var scope with
      | Some (Value.Integer n) ->
          if Integer_arithmetic.fits I32 n then Ok n else Error Overflow
      | Some
          ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
          | Array _ | Vector _ | Function _ | Region _ | Bit_string _ )
      | None ->
          Internal_error.at at "Bit_match: a size names no integer in scope")
  | Bit_size_operation { operator; left; right } ->
      Result.bind (size_value scope ~at left) (fun a ->
          Result.bind (size_value scope ~at right) (fun b ->
              Integer_arithmetic.arithmetic I32 (operation operator) a b))

(* An [int] value is a host [int]: the evaluator runs on 64-bit hosts. *)
let size scope ~at size =
  Result.map
    (fun n ->
      match Exact.to_small_int n with
      | Some n -> n
      | None -> Internal_error.at at "Bit_match: an int beyond the host's")
    (size_value scope ~at size)

(* --- The order rule *)

(* The state of one reading of a value: the layout, the value and the
   region it lives in, each field's width in bits once it is known, and
   the scope with the binders taken so far. *)
type cx = {
  layout : bit_field array;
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

(* Makes check [check] of field [j]: [Ok (Some width)] for a size that
   passes, the field's width in bits, [Ok None] for a start or end that
   passes, [Error reason] when it fails. *)
let make cx j check =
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

(* The known extent before field [taking] is taken: the end of the last
   field whose end check is static or fell due at a field already
   taken. *)
let known_extent cx all_checks taking =
  List.fold_left
    (fun extent (j, check, due) ->
      match (check, due) with
      | End, None -> max extent (field_end cx j)
      | End, Some d when d < taking -> max extent (field_end cx j)
      | End, Some _ | (Size | Start), _ -> extent)
    0 all_checks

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
  | None -> true
  | Some required -> (
      match field.format with
      | Bit_integer { signed; width; endian } ->
          Exact.equal required
            (integer_value cx.value ~at ~width ~signed ~endian)
      | Bit_run _ -> internal field "a literal or pin on a run of bits")

let parse scope fields ~home value =
  let layout = Array.of_list fields in
  let count = Array.length layout in
  let widths =
    Array.map
      (fun (field : bit_field) ->
        match field.format with
        | Bit_integer { width; _ } -> Some width
        | Bit_run _ -> None)
      layout
  in
  let cx = { layout; value; home; widths; scope } in
  let all_checks = checks layout in
  let make_due due_field =
    List.find_map
      (fun (j, check, due) ->
        if due <> due_field then None
        else
          match make cx j check with
          | Ok width ->
              Option.iter (fun width -> widths.(j) <- Some width) width;
              None
          | Error reason -> Some (j, reason))
      all_checks
  in
  (* The static checks, which give the static sizes their widths: typing
     refuses a layout whose static check fails, so none fails here. *)
  (match make_due None with
  | None -> ()
  | Some (j, _) -> internal layout.(j) "a static check fails");
  let length = Bit_string.length value in
  let rec take j =
    if j = count then
      let used = if count = 0 then 0 else field_end cx (count - 1) in
      Done { used; scope = cx.scope }
    else
      let at = start cx j in
      (* A final unsized field takes the rest of the value. *)
      (match layout.(j).format with
      | Bit_run { size = None; _ } -> widths.(j) <- Some (length - at)
      | Bit_run { size = Some _; _ } | Bit_integer _ -> ());
      if field_end cx j > length then
        Need (known_extent cx all_checks j - length)
      else if not (content cx j ~at) then
        Bad { reason = Literal; offset = at }
      else (
        bind cx j ~at;
        match make_due (Some j) with
        | Some (_, reason) -> Bad { reason; offset = at }
        | None -> take (j + 1))
  in
  take 0

let matches scope fields ~home value =
  match parse scope fields ~home value with
  | Done { used; scope } when used = Bit_string.length value -> Some scope
  | Done _ | Need _ | Bad _ -> None
