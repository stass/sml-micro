(* Bit_code: the code a bit pattern's fields and checks are made of.

   Every function appends its bindings to the block being built.  A check
   is written in continuation-passing style, over what [cx] makes of one
   ([guarding], [testing]): what follows it stands where it holds, so
   nothing after a failed check runs. *)

(* The bindings of the block being built, last first. *)
type builder = { mutable rev_bindings : Core_ir.binding list }

let built build =
  let builder = { rev_bindings = [] } in
  let given = build builder in
  (List.rev builder.rev_bindings, given)

let block build : Core_ir.block =
  let bindings, result = built build in
  { bindings; result }

let append builder bindings =
  builder.rev_bindings <- List.rev_append bindings builder.rev_bindings

let map_bindings builder f = builder.rev_bindings <- List.map f builder.rev_bindings

type failure = { leaves : Core_type.leaf list; failed : builder -> Core_ir.operand list }

type 'r cx = {
  names : Core_name.supply;
  choose : builder -> Span.t -> Core_ir.operand -> holds:(builder -> 'r) -> 'r;
}

let unchecked names =
  let choose _ span _ ~holds:_ = Internal_error.at span "a bit check where none is made" in
  { names; choose }

let check cx builder span condition k = cx.choose builder span condition ~holds:k

(* Computations *)

let integer_constant integer value : Core_ir.operand = Constant (Integer { integer; value })

let int_constant integer value = integer_constant integer (Exact.of_int value)

let define cx builder name span leaves computation : Core_ir.operand list =
  let defined = List.map (fun leaf -> Core_name.var cx.names name leaf span) leaves in
  builder.rev_bindings <- { Core_ir.defined; computation; span } :: builder.rev_bindings;
  List.map (fun var -> Core_ir.Var var) defined

(* The one leaf, of type [leaf], that [computation] defines. *)
let computed cx builder span leaf computation =
  match define cx builder "bits" span [ leaf ] computation with
  | [ operand ] -> operand
  | [] | _ :: _ :: _ -> Internal_error.at span "a computation of other than one leaf"

let arithmetic cx builder span integer operation left right =
  computed cx builder span (Integer integer)
    (Operation { operation = Arithmetic operation; at = Integer integer; left; right })

let ordering cx builder span integer ordering left right =
  computed cx builder span Bool
    (Operation { operation = Ordering ordering; at = Integer integer; left; right })

let equality cx builder span integer equality left right =
  computed cx builder span Bool
    (Operation { operation = Equality equality; at = Integer integer; left; right })

let bitwise cx builder span integer operation left right =
  computed cx builder span (Integer integer)
    (Integer_operation { operation; at = integer; left; right })

(* [operand], of type [from], as an [into]: its low bits, which are the
   same number wherever [into] holds it. *)
let low_bits cx builder span ~from ~into operand =
  if from = into then operand
  else
    computed cx builder span (Integer into)
      (Convert { from = Integer from; into = Integer into; misfit = Keep_low_bits; operand })

let shift cx builder span integer operation operand count =
  if count = 0 then operand
  else bitwise cx builder span integer operation operand (int_constant U32 count)

(* The low [count] bytes of [operand] in reverse order, zeros above them. *)
let reverse_bytes cx builder span integer ~count operand =
  computed cx builder span (Integer integer) (Reverse_bytes { at = integer; count; operand })

let guarding names { leaves; failed } =
  let choose builder span condition ~holds =
    let rule value body : Core_ir.rule =
      { patterns = [ Pat_constant (Bool value) ]; guard = None; body = block body }
    in
    define (unchecked names) builder "checked" span leaves
      (Match { subjects = [ condition ]; rules = [ rule true holds; rule false failed ] })
  in
  { names; choose }

let grown names build : Core_ir.tree =
  let builder = { rev_bindings = [] } in
  let next = build builder in
  match List.rev builder.rev_bindings with
  | [] -> next
  | bindings ->
      let gives =
        List.concat_map (fun ({ defined; _ } : Core_ir.binding) -> defined) bindings
      in
      let result = List.map (fun var -> Core_ir.Var var) gives in
      let step =
        Core_ir.copy_block names { bindings; result }
          ~free:(fun var -> Core_ir.Var var)
          ~step:ignore
      in
      Step { step; gives; next }

let testing names ~fails =
  let choose _ _ condition ~holds : Core_ir.tree =
    Test
      {
        test = { bindings = []; result = [ condition ] };
        pass = grown names holds;
        fail = grown names fails;
      }
  in
  { names; choose }

(* Fields *)

type field = { written : Bit_pattern.field; named : Core_ir.bit_field }

let integer_format span (field : field) =
  match field.written.format with
  | Bit_integer { signed; width; endian } -> (signed, width, endian)
  | Bit_run _ -> Internal_error.at span "an integer field expected of a run"

let is_content field =
  match field.written.term with
  | Bit_literal _ | Bit_pin _ -> true
  | Bit_bind _ | Bit_skip -> false

(* Values of fields *)

let bits_of integer = (Types.integer_form integer).bits

(* The signed integer type of a window value's width. *)
let signed_of (integer : Types.integer) : Types.integer =
  match integer with
  | U32 -> I32
  | U64 -> I64
  | I8 | I16 | I32 | I64 | U8 | U16 ->
      Internal_error.unlocated "a window value of other than u32 or u64"

let power_of_two exponent = Exact.shift_left (Exact.of_int 1) exponent

(* The value whose low [width] bits are set. *)
let low_ones width = Exact.subtract (power_of_two width) (Exact.of_int 1)

(* Whether a field's bytes stand in the input in reverse order. *)
let reversed ~width (endian : Ast.endian) =
  match endian with Little_endian -> width >= 16 | Big_endian -> false

(* [value]'s low [count] bytes in reverse order, as the byte reversal
   gives them. *)
let reversed_bytes value count =
  let byte k =
    match Exact.floor_divide value (power_of_two (8 * k)) with
    | Some above -> (
        match Exact.floor_modulo above (Exact.of_int 256) with
        | Some byte -> byte
        | None -> Internal_error.unlocated "a byte of no value")
    | None -> Internal_error.unlocated "a byte of no value"
  in
  List.fold_left
    (fun reversed k -> Exact.add (Exact.shift_left reversed 8) (byte k))
    Exact.zero (List.init count Fun.id)

(* The bits a field of [width] bits holds where its value is [value]:
   its two's-complement pattern, its bytes reversed for a little-endian
   field of more than one byte. *)
let field_bits ~width ~endian value =
  let pattern =
    match Exact.floor_modulo value (power_of_two width) with
    | Some pattern -> pattern
    | None -> Internal_error.unlocated "a field's bits of no value"
  in
  if reversed ~width endian then reversed_bytes pattern (width / 8) else pattern

(* A window's value, the type it is loaded at and its width in bits. *)
type loaded = { value : Core_ir.operand; at : Types.integer; window_width : int }

(* The field of [width] bits at [distance] bits from the start of
   [loaded], as the integer it binds: shifted to the bottom, its bytes
   reversed if it is little endian, then reduced to its width, with its
   sign where it has one. *)
let cut_field cx builder span loaded ~distance ~width ~signed ~endian =
  let window = loaded.at in
  let target = Bit_layout_check.field_integer ~signed ~width in
  let bottom =
    shift cx builder span window Shift_right_logical loaded.value
      (loaded.window_width - distance - width)
  in
  (* A reversal leaves zeros above the field's bytes. *)
  let ordered, clear_above =
    if reversed ~width endian then
      (reverse_bytes cx builder span window ~count:(width / 8) bottom, true)
    else (bottom, distance = 0)
  in
  if bits_of target = width then low_bits cx builder span ~from:window ~into:target ordered
  else if not signed then
    let masked =
      if clear_above then ordered
      else bitwise cx builder span window And ordered (integer_constant window (low_ones width))
    in
    low_bits cx builder span ~from:window ~into:target masked
  else
    let signed_window = signed_of window in
    let spare = bits_of window - width in
    let raised =
      shift cx builder span signed_window Shift_left
        (low_bits cx builder span ~from:window ~into:signed_window ordered)
        spare
    in
    low_bits cx builder span ~from:signed_window ~into:target
      (shift cx builder span signed_window Shift_right_arithmetic raised spare)

(* Places *)

(* Where a field starts in its subject: [delta] bits after [anchor], an
   [i64] computed at run time from a width known only then, or after the
   subject's start where there is none. *)
type place = { anchor : Core_ir.operand option; delta : int }

(* The position [place] names, an [i64]. *)
let position cx builder span { anchor; delta } =
  match anchor with
  | None -> int_constant I64 delta
  | Some anchor when delta = 0 -> anchor
  | Some anchor -> arithmetic cx builder span I64 Add anchor (int_constant I64 delta)

(* [place] as an [int], made only where the place is present, so it
   fits. *)
let int_position cx builder span place =
  match place.anchor with
  | None -> int_constant I32 place.delta
  | Some _ -> low_bits cx builder span ~from:I64 ~into:I32 (position cx builder span place)

(* The bit offset in the subject's owner of [place], an [int], made only
   where the place is present.  One checked addition to the subject's
   offset, none at the subject's start. *)
let owner_offset cx builder span ~offset place =
  match place with
  | { anchor = None; delta = 0 } -> offset
  | { anchor = None | Some _; delta = _ } ->
      arithmetic cx builder span I32 Add offset (int_position cx builder span place)

(* The length from [place] on of a subject [length] bits long. *)
let rest_length cx builder span ~length place =
  match place with
  | { anchor = None; delta = 0 } -> length
  | { anchor = None | Some _; delta = _ } ->
      arithmetic cx builder span I32 Subtract length (int_position cx builder span place)

(* The window of [width] bits at [start]: the displacement of the load
   holds a constant distance it has room for, the offset any other. *)
let load_window cx builder span ~owner ~offset ~width start =
  let base, displacement =
    if start.delta <= Isa.window_displacement_max then
      (owner_offset cx builder span ~offset { start with delta = 0 }, start.delta)
    else (owner_offset cx builder span ~offset start, 0)
  in
  let at = Core_ir.window_integer width in
  let value =
    computed cx builder span (Integer at)
      (Load_window { owner; offset = base; counted = In_bits; width; displacement })
  in
  { value; at; window_width = width }

(* Runs of adjacent literal and pin fields *)

(* [k builder] where [pin], of the type [integer], is a value of a field
   of [width] bits and its signedness. *)
let fits cx builder span pin integer ~signed ~width k =
  let bounded builder operation bound k =
    check cx builder span
      (ordering cx builder span integer operation pin (integer_constant integer bound))
      k
  in
  if width = bits_of integer then k builder
  else if not signed then bounded builder Less_or_equal (low_ones width) k
  else
    bounded builder Greater_or_equal
      (Exact.negate (power_of_two (width - 1)))
      (fun builder -> bounded builder Less_or_equal (low_ones (width - 1)) k)

type run = (field * int) list

let run_span (run : run) =
  match run with
  | (field, _) :: _ -> field.written.term_span
  | [] -> Internal_error.unlocated "a run of no field"

(* The distances from the window's start of the run's first bit and of the
   bit after its last. *)
let run_extent (run : run) =
  let bounds (first, _) (field, distance) =
    let _, width, _ = integer_format field.written.term_span field in
    (Int.min first distance, distance + width)
  in
  List.fold_left bounds (max_int, 0) run

let literal_value field =
  match field.written.term with
  | Bit_literal { negative; magnitude } ->
      let value = Exact.of_unsigned_int64 magnitude in
      if negative then Exact.negate value else value
  | Bit_pin _ | Bit_bind _ | Bit_skip ->
      Internal_error.at field.written.term_span "the value of a field of no literal"

let run_bits cx builder loaded run =
  let window = loaded.at and span = run_span run in
  let first, last = run_extent run in
  let bits =
    shift cx builder span window Shift_right_logical loaded.value (loaded.window_width - last)
  in
  if first = 0 then bits
  else bitwise cx builder span window And bits (integer_constant window (low_ones (last - first)))

(* The bits of [pin], a value of its field, as the window holds them, at
   the bottom. *)
let pin_bits cx builder span window pin integer ~width ~endian =
  let bits = low_bits cx builder span ~from:integer ~into:window pin in
  if reversed ~width endian then reverse_bytes cx builder span window ~count:(width / 8) bits
  else if width = bits_of window then bits
  else bitwise cx builder span window And bits (integer_constant window (low_ones width))

(* The bits of [field], a literal, at the bottom. *)
let literal_bits field =
  let _, width, endian = integer_format field.written.term_span field in
  field_bits ~width ~endian (literal_value field)

let literal_run (run : run) =
  let _, last = run_extent run in
  List.fold_left
    (fun bits (field, distance) ->
      let _, width, _ = integer_format field.written.term_span field in
      Exact.add bits (Exact.shift_left (literal_bits field) (last - distance - width)))
    Exact.zero run

let compare_run cx builder loaded run k =
  let window = loaded.at and span = run_span run in
  let _, last = run_extent run in
  let compare literals pins builder =
    let required =
      List.fold_left
        (fun required pin -> bitwise cx builder span window Or required pin)
        (integer_constant window literals) pins
    in
    let bits = run_bits cx builder loaded run in
    k (equality cx builder span window Equal_to bits required) builder
  in
  (* The required bits: those of the literals as one constant, and each
     pin's, in place. *)
  let rec required literals pins members builder =
    match members with
    | [] -> compare literals pins builder
    | (field, distance) :: rest -> (
        let signed, width, endian = integer_format span field in
        let above = last - distance - width in
        match (field.written.term, field.named) with
        | Bit_literal _, _ ->
            let bits = Exact.shift_left (literal_bits field) above in
            required (Exact.add literals bits) pins rest builder
        | Bit_pin _, Pinned pin ->
            let integer = Bit_layout_check.field_integer ~signed ~width in
            fits cx builder span pin integer ~signed ~width (fun builder ->
                let bits = pin_bits cx builder span window pin integer ~width ~endian in
                required literals
                  (shift cx builder span window Shift_left bits above :: pins)
                  rest builder)
        | (Bit_pin _ | Bit_bind _ | Bit_skip), (No_leaf | Value _ | View _ | Pinned _) ->
            Internal_error.at span "a run of other than literals and pins")
  in
  required Exact.zero [] run builder
