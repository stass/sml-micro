(* Bit_rule: the bit patterns of each rule as code of the rule.

   A pattern's fields are taken in field order, in continuation-passing
   style: a check is a match on its [bool] whose [true] block holds all
   that follows and whose [false] block is the guard's failure, so
   nothing after a failed check runs.  [walk] is what the fields taken so
   far gave.  Entry point: [program], at the end. *)

module Core_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Core_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Source_map = Map.Make (Value_var)

(* The bindings of the block being built, last first. *)
type builder = { mutable rev_bindings : Core_ir.binding list }

let block build : Core_ir.block =
  let builder = { rev_bindings = [] } in
  let result = build builder in
  { bindings = List.rev builder.rev_bindings; result }

let append builder bindings =
  builder.rev_bindings <- List.rev_append bindings builder.rev_bindings

(* What a guard results in where a check fails: the types of its leaves,
   and [false] followed by a value for each leaf it gives, which nothing
   reads. *)
type failure = { leaves : Core_type.leaf list; failed : Core_ir.operand list }

(* The rule being expanded: [failure] is its guard's, none for a rule
   that makes no check. *)
type cx = { names : Core_name.supply; failure : failure option }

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

(* [k builder] where [condition] holds; where it does not, the guard gives
   [false]. *)
let check cx builder span condition k =
  match cx.failure with
  | None -> Internal_error.at span "a bit check in a rule that makes none"
  | Some { leaves; failed } ->
      let rule value body : Core_ir.rule =
        { patterns = [ Pat_constant (Bool value) ]; guard = None; body }
      in
      define cx builder "checked" span leaves
        (Match
           {
             subjects = [ condition ];
             rules = [ rule true (block k); rule false (block (fun _ -> failed)) ];
           })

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

(* A field's width: known before the match runs, an [i64] computed at run
   time, or the rest of the subject. *)
type width = Static_width of int | Computed_width of Core_ir.operand | Rest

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

(* The walk of one pattern *)

(* A field as typing left it and as the core program names it. *)
type field = { written : Bit_pattern.field; named : Core_ir.bit_field }

(* A pattern as its walk reads it: [length64] is the subject's length as
   an [i64], where some place is computed at run time. *)
type subject = {
  pattern : Core_ir.bit_pattern;
  fields : field array;
  windows : Bit_windows.t list;
  length64 : Core_ir.operand option;
}

(* A view to make once every field is present: the variables of its
   offset and its length that the rule reads, where it starts and its
   width. *)
type view = {
  offset : Core_name.var option;
  length : Core_name.var option;
  place : place;
  width : width;
}

(* What the fields taken so far gave: [bound], the value of each variable
   that the rule's bit patterns bind; [values], those of this pattern's
   integer fields by the source's binder, as its sizes read them; and
   [views], the views to make, the last first. *)
type walk = {
  bound : Core_ir.operand Core_map.t;
  values : Core_ir.operand Source_map.t;
  views : view list;
}

let integer_format span (field : field) =
  match field.written.format with
  | Bit_integer { signed; width; endian } -> (signed, width, endian)
  | Bit_run _ -> Internal_error.at span "an integer field expected of a run"

(* The integer type that the field binding [var] binds, which a size
   reads. *)
let binder_integer subject var =
  let binds field =
    match field.written.term with
    | Bit_bind { var = bound; ty = _ } -> Value_var.equal bound var
    | Bit_skip | Bit_literal _ | Bit_pin _ -> false
  in
  let span = subject.pattern.span in
  match List.find_opt binds (Array.to_list subject.fields) with
  | Some field ->
      let signed, width, _ = integer_format span field in
      Bit_layout_check.field_integer ~signed ~width
  | None -> Internal_error.at span "a size names no field"

(* [k value builder] with [size]'s value, an [i64] in [int]'s range,
   where it has one: each name's value in [int], each operation's result
   in [int] and each divisor not zero, every other outcome the failure of
   the size's check. *)
let rec size_value cx subject walk (size : Bit_pattern.size) k builder =
  let span = subject.pattern.span in
  let least, greatest = (Exact.negate (power_of_two 31), low_ones 31) in
  let within value k builder =
    check cx builder span
      (ordering cx builder span I64 Greater_or_equal value (integer_constant I64 least))
      (fun builder ->
        check cx builder span
          (ordering cx builder span I64 Less_or_equal value (integer_constant I64 greatest))
          (k value))
  in
  match size with
  | Literal value -> k (integer_constant I64 value) builder
  | Name var -> (
      match Source_map.find_opt var walk.values with
      | Some value -> (
          let integer = binder_integer subject var in
          let widened builder =
            k (low_bits cx builder span ~from:integer ~into:I64 value) builder
          in
          match integer with
          | I8 | I16 | I32 | U8 | U16 -> widened builder
          | U32 | U64 ->
              check cx builder span
                (ordering cx builder span integer Less_or_equal value
                   (integer_constant integer greatest))
                widened
          | I64 -> within value k builder)
      | None -> (
          (* A constant: its value, or no value in [int]. *)
          match
            List.find_opt (fun (named, _) -> Value_var.equal named var) subject.pattern.constants
          with
          | None -> Internal_error.at span "a size's name with no value"
          | Some (_, value) ->
              if Exact.compare value least >= 0 && Exact.compare value greatest <= 0 then
                k (integer_constant I64 value) builder
              else
                check cx builder span
                  (Constant (Bool false))
                  (k (integer_constant I64 Exact.zero))))
  | Operation { operator; left; right } ->
      size_value cx subject walk left
        (fun left ->
          size_value cx subject walk right (fun right builder ->
              let result operation builder =
                within (arithmetic cx builder span I64 operation left right) k builder
              in
              let divided operation =
                check cx builder span
                  (equality cx builder span I64 Not_equal_to right (int_constant I64 0))
                  (result operation)
              in
              match operator with
              | Size_add -> result Add builder
              | Size_sub -> result Subtract builder
              | Size_mul -> result Multiply builder
              | Size_div -> divided Floor_divide
              | Size_mod -> divided Floor_modulo))
        builder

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

(* [k builder] where the run of adjacent literal and pin fields [run] of
   the window [loaded] holds what they require: one comparison of the
   run's bits with the bits its literals and pins make, after each pin is
   found to fit its field, so that a pin outside its field's range
   matches nothing.  [run] is the index and the distance of each field,
   the first of them first. *)
let compare_run cx builder subject loaded ~first run k =
  let window = loaded.at in
  let span = subject.fields.(fst first).written.term_span in
  let format j = integer_format span subject.fields.(j) in
  let first_distance = snd first in
  let run_end =
    List.fold_left
      (fun _ (j, distance) ->
        let _, width, _ = format j in
        distance + width)
      first_distance run
  in
  let compare literals pins builder =
    let required =
      List.fold_left
        (fun required pin -> bitwise cx builder span window Or required pin)
        (integer_constant window literals) pins
    in
    let bits =
      shift cx builder span window Shift_right_logical loaded.value (loaded.window_width - run_end)
    in
    let bits =
      if first_distance = 0 then bits
      else
        bitwise cx builder span window And bits
          (integer_constant window (low_ones (run_end - first_distance)))
    in
    check cx builder span (equality cx builder span window Equal_to bits required) k
  in
  (* The bits of [pin], a value of its field, as the window holds them,
     at the bottom. *)
  let pin_bits builder pin integer ~width ~endian =
    let bits = low_bits cx builder span ~from:integer ~into:window pin in
    if reversed ~width endian then reverse_bytes cx builder span window ~count:(width / 8) bits
    else if width = bits_of window then bits
    else bitwise cx builder span window And bits (integer_constant window (low_ones width))
  in
  (* The required bits: those of the literals as one constant, and each
     pin's, in place. *)
  let rec required literals pins members builder =
    match members with
    | [] -> compare literals pins builder
    | (j, distance) :: rest -> (
        let signed, width, endian = format j in
        let above = run_end - distance - width in
        match (subject.fields.(j).written.term, subject.fields.(j).named) with
        | Bit_literal { negative; magnitude }, _ ->
            let value = Exact.of_unsigned_int64 magnitude in
            let value = if negative then Exact.negate value else value in
            let placed = Exact.shift_left (field_bits ~width ~endian value) above in
            required (Exact.add literals placed) pins rest builder
        | Bit_pin _, Pinned pin ->
            let integer = Bit_layout_check.field_integer ~signed ~width in
            fits cx builder span pin integer ~signed ~width (fun builder ->
                let bits = pin_bits builder pin integer ~width ~endian in
                required literals
                  (shift cx builder span window Shift_left bits above :: pins)
                  rest builder)
        | (Bit_pin _ | Bit_bind _ | Bit_skip), (No_leaf | Value _ | View _ | Pinned _) ->
            Internal_error.at span "a run of other than literals and pins")
  in
  required Exact.zero [] run builder

let is_content field =
  match field.written.term with
  | Bit_literal _ | Bit_pin _ -> true
  | Bit_bind _ | Bit_skip -> false

(* [k walk builder] once [window], which starts at [start], is loaded, in
   one step, each field it holds bound, and each run of adjacent literal
   and pin fields compared with what its fields require as one value. *)
let load_window cx subject (window : Bit_windows.t) start walk k builder =
  let { Core_ir.span; owner; offset; _ } = subject.pattern in
  let base, displacement =
    if start.delta <= Isa.window_displacement_max then
      (owner_offset cx builder span ~offset { start with delta = 0 }, start.delta)
    else (owner_offset cx builder span ~offset start, 0)
  in
  let window_width = window.width in
  let at = Core_ir.window_integer window_width in
  let value =
    computed cx builder span (Integer at)
      (Load_window { owner; offset = base; width = window_width; displacement })
  in
  let loaded = { value; at; window_width } in
  (* The adjacent content fields of [members] that follow the field [j],
     and the members after them. *)
  let rec run_after j members =
    match members with
    | ((next, _) as member) :: rest when next = j + 1 && is_content subject.fields.(next) ->
        let run, after = run_after next rest in
        (member :: run, after)
    | _ :: _ | [] -> ([], members)
  in
  let rec each members walk builder =
    match members with
    | [] -> k walk builder
    | ((j, distance) as first) :: rest -> (
        let field = subject.fields.(j) in
        let span = field.written.term_span in
        match field.written.term with
        | Bit_literal _ | Bit_pin _ ->
            let run, rest = run_after j rest in
            compare_run cx builder subject loaded ~first (first :: run) (each rest walk)
        | Bit_bind { var; ty = _ } ->
            let signed, width, endian = integer_format span field in
            let value = cut_field cx builder span loaded ~distance ~width ~signed ~endian in
            let bound =
              match field.named with
              | Value named -> Core_map.add named value walk.bound
              | No_leaf | View _ | Pinned _ -> walk.bound
            in
            each rest { walk with bound; values = Source_map.add var value walk.values } builder
        | Bit_skip -> Internal_error.at span "a field of a window with no value")
  in
  each window.fields walk builder

(* [bound] with the offset and the length of [view] that the rule
   reads. *)
let made_view cx builder { Core_ir.span; offset; length; _ } bound view =
  let bind named value bound =
    match named with None -> bound | Some var -> Core_map.add var (value ()) bound
  in
  bound
  |> bind view.offset (fun () -> owner_offset cx builder span ~offset view.place)
  |> bind view.length (fun () ->
         match view.width with
         | Static_width width -> int_constant I32 width
         | Computed_width width -> low_bits cx builder span ~from:I64 ~into:I32 width
         | Rest ->
             arithmetic cx builder span I32 Subtract length
               (int_position cx builder span view.place))

(* [k bound builder] once every field of [subject] that the rule reads is
   taken and every check of [subject] beyond its length has passed.

   A field's width, and a start that is not static, are found when the
   field is reached; a width read from the input moves the place of every
   later field to an [i64] computed at run time, compared with the length
   before anything at it is read.  Each window is loaded at its last
   field, once the presence of that field is established: by the length
   pattern in the static prefix, else by a comparison of its end with the
   length.  Views are made last, once the leftover input, or the rest's
   start, is compared, when every field is present.  An end check needs no
   step of its own: a field's end not above the length fits [int]. *)
let take_fields cx subject bound k builder =
  let { Core_ir.span; layout = { schedule; fields = _ }; _ } = subject.pattern in
  (* [k builder] where [condition builder at length64] holds, [at] the
     position of [place]; at once in the static prefix, whose presence the
     length pattern establishes. *)
  let reaching condition place k builder =
    match (place.anchor, subject.length64) with
    | None, _ -> k builder
    | Some _, Some length64 ->
        let at = position cx builder span place in
        check cx builder span (condition builder at length64) k
    | Some _, None -> Internal_error.at span "a place computed at run time in a static layout"
  in
  let present place =
    reaching (fun builder -> ordering cx builder span I64 Less_or_equal) place
  in
  let at_end place =
    reaching (fun builder -> equality cx builder span I64 Equal_to) place
  in
  let starts_checked j =
    List.exists
      (fun ((check : Bit_layout_check.check), (due : Bit_layout_check.due)) ->
        match (check, due) with
        | Start, Due_at _ -> true
        | Start, Static | (Presence | Content | Size | End), _ -> false)
      (Bit_layout_check.checks schedule j)
  in
  let aligned j place k builder =
    if starts_checked j then
      let phase =
        bitwise cx builder span I64 And (position cx builder span place) (int_constant I64 7)
      in
      check cx builder span
        (equality cx builder span I64 Equal_to phase (int_constant I64 0))
        k
    else k builder
  in
  let finish walk builder =
    let bound =
      List.fold_left (made_view cx builder subject.pattern) walk.bound (List.rev walk.views)
    in
    k bound builder
  in
  (* [walk] with the view field [j] binds, at [place] and of [width]. *)
  let viewed j place width walk =
    match subject.fields.(j).named with
    | View { offset; length } ->
        { walk with views = { offset; length; place; width } :: walk.views }
    | No_leaf | Value _ | Pinned _ -> walk
  in
  let rec take j place walk builder =
    if j = Array.length subject.fields then at_end place (finish walk) builder
    else
      aligned j place
        (fun builder ->
          match
            (Bit_layout_check.static_width schedule j, subject.fields.(j).written.format)
          with
          | Some width, _ -> taken j place (Static_width width) walk builder
          | None, Bit_run { size = None; _ } ->
              present place (finish (viewed j place Rest walk)) builder
          | None, Bit_run { size = Some size; max; run } ->
              size_value cx subject walk size
                (sized run max (fun width -> taken j place (Computed_width width) walk))
                builder
          | None, Bit_integer _ ->
              Internal_error.at span "an integer field of no static width")
        builder
  (* [k width builder] with the width in bits of a [run] of the size
     [size], where [size] is not negative and at most [max]. *)
  and sized (run : Ast.run) max k size builder =
    let bounded k builder =
      match max with
      | None -> k builder
      | Some max ->
          check cx builder span
            (ordering cx builder span I64 Less_or_equal size (int_constant I64 max))
            k
    in
    check cx builder span
      (ordering cx builder span I64 Greater_or_equal size (int_constant I64 0))
      (bounded (fun builder ->
           let width =
             match run with
             | Bytes_run -> arithmetic cx builder span I64 Multiply size (int_constant I64 8)
             | Bits_run | Pad_run -> size
           in
           k width builder))
  (* Field [j] at [place], of [width]: the window it ends loaded, its view
     noted, then the next field. *)
  and taken j place width walk builder =
    let next =
      match width with
      | Static_width width -> { place with delta = place.delta + width }
      | Computed_width width ->
          let start = position cx builder span place in
          { anchor = Some (arithmetic cx builder span I64 Add start width); delta = 0 }
      | Rest -> Internal_error.at span "a field after the rest"
    in
    let onward walk = take (j + 1) next (viewed j place width walk) in
    match List.find_opt (fun window -> Bit_windows.last window = j) subject.windows with
    | None -> onward walk builder
    | Some window ->
        let start = { next with delta = next.delta - window.width } in
        present next (load_window cx subject window start walk onward) builder
  in
  take 0 { anchor = None; delta = 0 } { bound; values = Source_map.empty; views = [] } builder

(* [pattern] as its walk reads it, its length widened in [builder] where a
   place is computed at run time: where some width but the rest's, which
   is the subject's own length less its start, is not static. *)
let subject_of cx builder (pattern : Core_ir.bit_pattern) =
  let layout = pattern.layout in
  let fields =
    Array.of_list
      (List.map2 (fun written named -> { written; named }) layout.fields pattern.fields)
  in
  let read_by_sizes =
    List.concat_map
      (fun (field : Bit_pattern.field) ->
        match field.format with
        | Bit_run { size = Some size; _ } -> Bit_size.names size
        | Bit_run { size = None; _ } | Bit_integer _ -> [])
      layout.fields
  in
  let has_value j =
    match (fields.(j).written.term, fields.(j).named) with
    | (Bit_literal _ | Bit_pin _), _ | Bit_bind _, Value _ -> true
    | Bit_bind { var; ty = _ }, (No_leaf | View _ | Pinned _) ->
        List.exists (Value_var.equal var) read_by_sizes
    | Bit_skip, _ -> false
  in
  let computed_width j =
    match (Bit_layout_check.static_width layout.schedule j, fields.(j).written.format) with
    | Some _, _ | None, Bit_run { size = None; _ } -> false
    | None, (Bit_run { size = Some _; _ } | Bit_integer _) -> true
  in
  let length64 =
    if List.exists computed_width (List.init (Array.length fields) Fun.id) then
      Some (low_bits cx builder pattern.span ~from:I32 ~into:I64 pattern.length)
    else None
  in
  { pattern; fields; windows = Bit_windows.divide layout ~has_value; length64 }

(* [k bound builder] once the fields of each of [patterns], in turn, are
   taken. *)
let rec take_all cx patterns bound k builder =
  match patterns with
  | [] -> k bound builder
  | pattern :: rest ->
      take_fields cx (subject_of cx builder pattern) bound (fun bound -> take_all cx rest bound k)
        builder

(* The rule *)

let rec length_only (pattern : Core_ir.pattern) : Core_ir.pattern =
  match pattern with
  | Pat_wildcard | Pat_constant _ | Pat_length _ -> pattern
  | Pat_constructor { constructor; payload } ->
      Pat_constructor { constructor; payload = List.map length_only payload }
  | Pat_bind { var; pattern } -> Pat_bind { var; pattern = length_only pattern }
  | Pat_bits { subject; layout; _ } -> (
      match Bit_test.lengths (Bit_test.read layout) with
      | Exactly length -> Pat_length { bound = Exactly length; subject }
      | At_least 0 -> Pat_wildcard
      | At_least length -> Pat_length { bound = At_least length; subject })

(* The variables [patterns] bind that [body] reads, in field order, a
   view's offset before its length. *)
let read_by (body : Core_ir.block) patterns =
  let read =
    List.fold_left
      (fun read ((operand : Core_ir.operand), _) ->
        match operand with Var var -> Core_set.add var read | Constant _ -> read)
      Core_set.empty (Core_tree.uses body)
  in
  List.concat_map Core_ir.bound_by_bits patterns
  |> List.filter (fun var -> Core_set.mem var read)

let value_of bound var =
  match Core_map.find_opt var bound with
  | Some value -> value
  | None ->
      Internal_error.at (Core_name.var_span var) "a variable of a bit pattern that no field gave"

(* The guard that takes the fields of [patterns], makes their checks and
   runs [guard]; it gives what [guard] gives, then [given], variables of
   [patterns]. *)
let guard_of names patterns (guard : Core_ir.guard option) given : Core_ir.guard =
  let own = Option.fold ~none:[] ~some:(fun (guard : Core_ir.guard) -> guard.gives) guard in
  let gives = own @ given in
  let unread var : Core_ir.operand =
    match Core_name.var_type var with
    | Integer integer -> integer_constant integer Exact.zero
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Function _ ->
        Internal_error.at (Core_name.var_span var) "a guard over bits gives other than an integer"
  in
  let failure =
    {
      leaves = Bool :: List.map Core_name.var_type gives;
      failed = Constant (Bool false) :: List.map unread gives;
    }
  in
  let passed bound builder =
    match guard with
    | None -> [ Core_ir.Constant (Bool true) ]
    | Some { test; gives = _ } ->
        let free var = Option.value (Core_map.find_opt var bound) ~default:(Core_ir.Var var) in
        let test = Core_ir.copy_block names test ~free ~step:ignore in
        append builder test.bindings;
        test.result
  in
  let test =
    block
      (take_all { names; failure = Some failure } patterns Core_map.empty (fun bound builder ->
           let passed = passed bound builder in
           passed @ List.map (value_of bound) given))
  in
  { test; gives }

(* [body] after the fields of [patterns], which make no check.  The
   bindings that take the fields define the variables of [patterns]: each
   value is a leaf of its own that one of them defines, renamed to the
   variable it is the value of.  It is one because a field is cut or its
   view computed for that field alone, and a pattern binds no offset or
   length that is an operand in scope already. *)
let body_of names patterns (body : Core_ir.block) =
  let renamed bound =
    let named =
      Core_map.fold
        (fun var (value : Core_ir.operand) named ->
          match value with
          | Var value -> Core_map.add value var named
          | Constant _ ->
              Internal_error.at (Core_name.var_span var) "a field whose value is a constant")
        bound Core_map.empty
    in
    let var var = Option.value (Core_map.find_opt var named) ~default:var in
    let operand (operand : Core_ir.operand) : Core_ir.operand =
      match operand with Var read -> Var (var read) | Constant _ -> operand
    in
    fun { Core_ir.defined; computation; span } ->
      {
        Core_ir.defined = List.map var defined;
        computation = Core_ir.map_operands operand computation;
        span;
      }
  in
  block
    (take_all { names; failure = None } patterns Core_map.empty (fun bound builder ->
         builder.rev_bindings <- List.map (renamed bound) builder.rev_bindings;
         append builder body.bindings;
         body.result))

(* [rule] with its own bit patterns made code; those of the matches inside
   it stay. *)
let expanded names (rule : Core_ir.rule) : Core_ir.rule =
  match Core_tree.bit_patterns rule.patterns with
  | [] -> rule
  | bits -> (
      let patterns = List.map length_only rule.patterns in
      let tested (pattern : Core_ir.bit_pattern) =
        Bit_test.tested (Bit_test.read pattern.layout)
      in
      match rule.guard with
      | None when not (List.exists tested bits) ->
          { patterns; guard = None; body = body_of names bits rule.body }
      | (None | Some _) as guard ->
          let guard = guard_of names bits guard (read_by rule.body bits) in
          { patterns; guard = Some guard; body = rule.body })

let rec bindings names = List.map (binding names)

and binding names (binding : Core_ir.binding) : Core_ir.binding =
  let computation =
    match binding.computation with
    | Match { subjects; rules } ->
        Core_ir.Match { subjects; rules = List.map (expanded names) rules }
    | ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Decide _
      | Region_block _ ) as other ->
        other
  in
  { binding with computation = Core_ir.map_sub_blocks (bindings names) computation }

let program names (program : Core_ir.program) =
  let func (func : Core_ir.func) =
    Core_ir.updated func ~bindings:(bindings names func.body.bindings)
  in
  { program with functions = List.map func program.functions }
