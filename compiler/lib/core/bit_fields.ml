(* Bit_fields: what every walk of a bit pattern takes its fields with (see
   the interface). *)

module Core_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Core_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Source_map = Map.Make (Value_var)

(* A field's width: known before the match runs, an [i64] computed at run
   time, or the rest of the subject. *)
type width = Static_width of int | Computed_width of Core_ir.operand | Rest

(* A pattern as its walk reads it: the walk takes the fields from [first],
   which starts at the constant position [start], on; [known] holds the
   values that sizes read of the fields before it; [length64] is the
   subject's length as an [i64], where some place is computed at run
   time. *)
type subject = {
  pattern : Core_ir.bit_pattern;
  fields : Bit_code.field array;
  first : int;
  start : int;
  known : Core_ir.operand Source_map.t;
  windows : Bit_windows.t list;
  length64 : Core_ir.operand option;
}

(* A view to make once every field is present: the variables of its
   offset and its length that the rule reads, where it starts and its
   width. *)
type view = {
  offset : Core_name.var option;
  length : Core_name.var option;
  place : Bit_code.place;
  width : width;
}

(* What the fields taken so far gave: [bound], the value of each variable
   that the rule's bit patterns bind; [values], those of this pattern's
   integer fields by the source's binder, as its sizes read them; [sizes],
   the values of the sizes computed so far that are operations; and
   [views], the views to make, the last first. *)
type walk = {
  bound : Core_ir.operand Core_map.t;
  values : Core_ir.operand Source_map.t;
  sizes : (Bit_pattern.size * Core_ir.operand) list;
  views : view list;
}

(* The integer type that the field binding [var] binds, which a size
   reads. *)
let binder_integer subject var =
  let binds (field : Bit_code.field) =
    match field.written.term with
    | Bit_bind { var = bound; ty = _ } -> Value_var.equal bound var
    | Bit_skip | Bit_literal _ | Bit_pin _ -> false
  in
  let span = subject.pattern.span in
  match List.find_opt binds (Array.to_list subject.fields) with
  | Some field ->
      let signed, width, _ = Bit_code.integer_format span field in
      Bit_layout_check.field_integer ~signed ~width
  | None -> Internal_error.at span "a size names no field"

let rec same_size (a : Bit_pattern.size) (b : Bit_pattern.size) =
  match (a, b) with
  | Literal a, Literal b -> Exact.equal a b
  | Name a, Name b -> Value_var.equal a b
  | Operation a, Operation b ->
      a.operator = b.operator && same_size a.left b.left && same_size a.right b.right
  | (Literal _ | Name _ | Operation _), (Literal _ | Name _ | Operation _) -> false

(* [k walk value builder] with [size]'s value, an [i64] in [int]'s range,
   where it has one: each name's value in [int], each operation's result
   in [int] and each divisor not zero, every other outcome the failure of
   the size's check.  An operation already in [walk.sizes] is not computed
   again, and the [walk] given has every one computed here: what follows
   runs only where their checks have passed. *)
let rec size_value cx subject walk (size : Bit_pattern.size) k builder =
  let span = subject.pattern.span in
  let least, greatest = (Exact.negate (Bit_code.power_of_two 31), Bit_code.low_ones 31) in
  let within value k builder =
    Bit_code.check cx builder span
      (Bit_code.ordering cx builder span I64 Greater_or_equal value
         (Bit_code.integer_constant I64 least))
      (fun builder ->
        Bit_code.check cx builder span
          (Bit_code.ordering cx builder span I64 Less_or_equal value
             (Bit_code.integer_constant I64 greatest))
          (k value))
  in
  match size with
  | Literal value -> k walk (Bit_code.integer_constant I64 value) builder
  | Name var -> (
      match Source_map.find_opt var walk.values with
      | Some value -> (
          let integer = binder_integer subject var in
          let widened builder =
            k walk (Bit_code.low_bits cx builder span ~from:integer ~into:I64 value) builder
          in
          match integer with
          | I8 | I16 | I32 | U8 | U16 -> widened builder
          | U32 | U64 ->
              Bit_code.check cx builder span
                (Bit_code.ordering cx builder span integer Less_or_equal value
                   (Bit_code.integer_constant integer greatest))
                widened
          | I64 -> within value (k walk) builder)
      | None -> (
          (* A constant: its value, or no value in [int]. *)
          match
            List.find_opt (fun (named, _) -> Value_var.equal named var) subject.pattern.constants
          with
          | None -> Internal_error.at span "a size's name with no value"
          | Some (_, value) ->
              if Exact.compare value least >= 0 && Exact.compare value greatest <= 0 then
                k walk (Bit_code.integer_constant I64 value) builder
              else
                Bit_code.check cx builder span
                  (Constant (Bool false))
                  (k walk (Bit_code.integer_constant I64 Exact.zero))))
  | Operation { operator; left; right } -> (
      match List.find_opt (fun (computed, _) -> same_size computed size) walk.sizes with
      | Some (_, value) -> k walk value builder
      | None ->
          size_value cx subject walk left
            (fun walk left ->
              size_value cx subject walk right (fun walk right builder ->
                  let given value = k { walk with sizes = (size, value) :: walk.sizes } value in
                  let result operation builder =
                    within (Bit_code.arithmetic cx builder span I64 operation left right) given
                      builder
                  in
                  let divided operation =
                    Bit_code.check cx builder span
                      (Bit_code.equality cx builder span I64 Not_equal_to right
                         (Bit_code.int_constant I64 0))
                      (result operation)
                  in
                  match operator with
                  | Size_add -> result Add builder
                  | Size_sub -> result Subtract builder
                  | Size_mul -> result Multiply builder
                  | Size_div -> divided Floor_divide
                  | Size_mod -> divided Floor_modulo))
            builder)

(* [k width builder] with the width in bits of a [run] of the size
   [size], where [size] is not negative and at most [max]. *)
let sized cx subject (run : Ast.run) max k size builder =
  let span = subject.pattern.span in
  let bounded k builder =
    match max with
    | None -> k builder
    | Some max ->
        Bit_code.check cx builder span
          (Bit_code.ordering cx builder span I64 Less_or_equal size (Bit_code.int_constant I64 max))
          k
  in
  Bit_code.check cx builder span
    (Bit_code.ordering cx builder span I64 Greater_or_equal size (Bit_code.int_constant I64 0))
    (bounded (fun builder ->
         let width =
           match run with
           | Bytes_run ->
               Bit_code.arithmetic cx builder span I64 Multiply size (Bit_code.int_constant I64 8)
           | Bits_run | Pad_run -> size
         in
         k width builder))

let computed_width cx subject walk j k builder =
  match subject.fields.(j).written.format with
  | Bit_run { size = Some size; max; run } ->
      size_value cx subject walk size
        (fun walk -> sized cx subject run max (k walk))
        builder
  | Bit_run { size = None; _ } | Bit_integer _ ->
      Internal_error.at subject.pattern.span "a width computed of a field with no size"

let after cx builder subject (place : Bit_code.place) width : Bit_code.place =
  let span = subject.pattern.span in
  match width with
  | Static_width width -> { place with delta = place.delta + width }
  | Computed_width width ->
      let start = Bit_code.position cx builder span place in
      { anchor = Some (Bit_code.arithmetic cx builder span I64 Add start width); delta = 0 }
  | Rest -> Internal_error.at span "a field after the rest"

let aligned cx subject place k builder =
  let span = subject.pattern.span in
  let phase =
    Bit_code.bitwise cx builder span I64 And
      (Bit_code.position cx builder span place)
      (Bit_code.int_constant I64 7)
  in
  Bit_code.check cx builder span
    (Bit_code.equality cx builder span I64 Equal_to phase (Bit_code.int_constant I64 0))
    k

let load cx subject builder (window : Bit_windows.t) start =
  let { Core_ir.span; owner; offset; _ } = subject.pattern in
  Bit_code.load_window cx builder span ~owner ~offset ~width:window.width start

let bind cx subject builder loaded ~distance j walk =
  let field = subject.fields.(j) in
  let span = field.written.term_span in
  match field.written.term with
  | Bit_bind { var; ty = _ } ->
      let signed, width, endian = Bit_code.integer_format span field in
      let value = Bit_code.cut_field cx builder span loaded ~distance ~width ~signed ~endian in
      let bound =
        match field.named with
        | Value named -> Core_map.add named value walk.bound
        | No_leaf | View _ | Pinned _ -> walk.bound
      in
      { walk with bound; values = Source_map.add var value walk.values }
  | Bit_literal _ | Bit_pin _ | Bit_skip ->
      Internal_error.at span "a field of a window that binds no value"

let viewed subject j place width walk =
  match subject.fields.(j).named with
  | View { offset; length } ->
      { walk with views = { offset; length; place; width } :: walk.views }
  | No_leaf | Value _ | Pinned _ -> walk

let run_after subject j members =
  let rec run_after j members =
    match members with
    | ((next, _) as member) :: rest
      when next = j + 1 && Bit_code.is_content subject.fields.(next) ->
        let run, after = run_after next rest in
        (member :: run, after)
    | _ :: _ | [] -> ([], members)
  in
  run_after j members

(* [bound] with the offset and the length of [view] that the rule
   reads. *)
let made_view cx builder { Core_ir.span; offset; length; _ } bound view =
  let bind named value bound =
    match named with None -> bound | Some var -> Core_map.add var (value ()) bound
  in
  bound
  |> bind view.offset (fun () -> Bit_code.owner_offset cx builder span ~offset view.place)
  |> bind view.length (fun () ->
         match view.width with
         | Static_width width -> Bit_code.int_constant I32 width
         | Computed_width width -> Bit_code.low_bits cx builder span ~from:I64 ~into:I32 width
         | Rest -> Bit_code.rest_length cx builder span ~length view.place)

let with_views cx builder subject walk =
  List.fold_left (made_view cx builder subject.pattern) walk.bound (List.rev walk.views)

let size_names (field : Bit_pattern.field) =
  match field.format with
  | Bit_run { size = Some size; _ } -> Bit_size.names size
  | Bit_run { size = None; _ } | Bit_integer _ -> []

let read_by_size (layout : Bit_pattern.t) var =
  List.exists
    (fun field -> List.exists (Value_var.equal var) (size_names field))
    layout.fields

(* [pattern] as its walk reads it, all of it or its [late] fields, its length
   widened in [builder] where a place is computed at run time: where some
   width but the rest's, which is the subject's own length less its start,
   is not static. *)
let subject_of cx builder ~late (pattern : Core_ir.bit_pattern) =
  let layout = pattern.layout in
  let fields =
    Array.of_list
      (List.map2
         (fun written named : Bit_code.field -> { written; named })
         layout.fields pattern.fields)
  in
  let first, start =
    if not late then (0, 0)
    else
      let test = Bit_test.read layout in
      let (Exactly end_ | At_least end_) = Bit_test.lengths test in
      (Bit_test.static_fields test, end_)
  in
  let known =
    Array.to_list (Array.sub fields 0 first)
    |> List.filter_map (fun (field : Bit_code.field) ->
           match (field.written.term, field.named) with
           | Bit_bind { var; ty = _ }, Value value -> Some (var, Core_ir.Var value)
           | ( (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _),
               (Value _ | No_leaf | View _ | Pinned _) ) ->
               None)
    |> Source_map.of_list
  in
  let has_value j =
    j >= first
    &&
    match (fields.(j).written.term, fields.(j).named) with
    | (Bit_literal _ | Bit_pin _), _ | Bit_bind _, Value _ -> true
    | Bit_bind { var; ty = _ }, (No_leaf | View _ | Pinned _) ->
        read_by_size layout var
    | Bit_skip, _ -> false
  in
  let computed_width j =
    match (Bit_layout_check.static_width layout.schedule j, fields.(j).written.format) with
    | Some _, _ | None, Bit_run { size = None; _ } -> false
    | None, (Bit_run { size = Some _; _ } | Bit_integer _) -> true
  in
  let length64 =
    if List.exists computed_width (List.init (Array.length fields) Fun.id) then
      Some (Bit_code.low_bits cx builder pattern.span ~from:I32 ~into:I64 pattern.length)
    else None
  in
  let windows = Bit_windows.divide layout ~has_value in
  { pattern; fields; first; start; known; windows; length64 }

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
