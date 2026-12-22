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

(* A field's width: known before the match runs, an [i64] computed at run
   time, or the rest of the subject. *)
type width = Static_width of int | Computed_width of Core_ir.operand | Rest

(* The walk of one pattern *)

(* A pattern as its walk reads it: [length64] is the subject's length as
   an [i64], where some place is computed at run time. *)
type subject = {
  pattern : Core_ir.bit_pattern;
  fields : Bit_code.field array;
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
   integer fields by the source's binder, as its sizes read them; and
   [views], the views to make, the last first. *)
type walk = {
  bound : Core_ir.operand Core_map.t;
  values : Core_ir.operand Source_map.t;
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

(* [k value builder] with [size]'s value, an [i64] in [int]'s range,
   where it has one: each name's value in [int], each operation's result
   in [int] and each divisor not zero, every other outcome the failure of
   the size's check. *)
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
  | Literal value -> k (Bit_code.integer_constant I64 value) builder
  | Name var -> (
      match Source_map.find_opt var walk.values with
      | Some value -> (
          let integer = binder_integer subject var in
          let widened builder =
            k (Bit_code.low_bits cx builder span ~from:integer ~into:I64 value) builder
          in
          match integer with
          | I8 | I16 | I32 | U8 | U16 -> widened builder
          | U32 | U64 ->
              Bit_code.check cx builder span
                (Bit_code.ordering cx builder span integer Less_or_equal value
                   (Bit_code.integer_constant integer greatest))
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
                k (Bit_code.integer_constant I64 value) builder
              else
                Bit_code.check cx builder span
                  (Constant (Bool false))
                  (k (Bit_code.integer_constant I64 Exact.zero))))
  | Operation { operator; left; right } ->
      size_value cx subject walk left
        (fun left ->
          size_value cx subject walk right (fun right builder ->
              let result operation builder =
                within (Bit_code.arithmetic cx builder span I64 operation left right) k builder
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
        builder

(* [k walk builder] once [window], which starts at [start], is loaded, in
   one step, each field it holds bound, and each run of adjacent literal
   and pin fields compared with what its fields require as one value. *)
let take_window cx subject (window : Bit_windows.t) start walk k builder =
  let { Core_ir.span; owner; offset; _ } = subject.pattern in
  let loaded =
    Bit_code.load_window cx builder span ~owner ~offset ~width:window.width start
  in
  (* The adjacent content fields of [members] that follow the field [j],
     and the members after them. *)
  let rec run_after j members =
    match members with
    | ((next, _) as member) :: rest
      when next = j + 1 && Bit_code.is_content subject.fields.(next) ->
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
            let run =
              List.map (fun (j, distance) -> (subject.fields.(j), distance)) (first :: run)
            in
            Bit_code.compare_run cx builder loaded run (each rest walk)
        | Bit_bind { var; ty = _ } ->
            let signed, width, endian = Bit_code.integer_format span field in
            let value =
              Bit_code.cut_field cx builder span loaded ~distance ~width ~signed ~endian
            in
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
  |> bind view.offset (fun () -> Bit_code.owner_offset cx builder span ~offset view.place)
  |> bind view.length (fun () ->
         match view.width with
         | Static_width width -> Bit_code.int_constant I32 width
         | Computed_width width -> Bit_code.low_bits cx builder span ~from:I64 ~into:I32 width
         | Rest ->
             Bit_code.arithmetic cx builder span I32 Subtract length
               (Bit_code.int_position cx builder span view.place))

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
  let reaching condition (place : Bit_code.place) k builder =
    match (place.anchor, subject.length64) with
    | None, _ -> k builder
    | Some _, Some length64 ->
        let at = Bit_code.position cx builder span place in
        Bit_code.check cx builder span (condition builder at length64) k
    | Some _, None -> Internal_error.at span "a place computed at run time in a static layout"
  in
  let present place =
    reaching (fun builder -> Bit_code.ordering cx builder span I64 Less_or_equal) place
  in
  let at_end place =
    reaching (fun builder -> Bit_code.equality cx builder span I64 Equal_to) place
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
        Bit_code.bitwise cx builder span I64 And
          (Bit_code.position cx builder span place)
          (Bit_code.int_constant I64 7)
      in
      Bit_code.check cx builder span
        (Bit_code.equality cx builder span I64 Equal_to phase (Bit_code.int_constant I64 0))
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
  let rec take j (place : Bit_code.place) walk builder =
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
          Bit_code.check cx builder span
            (Bit_code.ordering cx builder span I64 Less_or_equal size
               (Bit_code.int_constant I64 max))
            k
    in
    Bit_code.check cx builder span
      (Bit_code.ordering cx builder span I64 Greater_or_equal size (Bit_code.int_constant I64 0))
      (bounded (fun builder ->
           let width =
             match run with
             | Bytes_run ->
                 Bit_code.arithmetic cx builder span I64 Multiply size
                   (Bit_code.int_constant I64 8)
             | Bits_run | Pad_run -> size
           in
           k width builder))
  (* Field [j] at [place], of [width]: the window it ends loaded, its view
     noted, then the next field. *)
  and taken j (place : Bit_code.place) width walk builder =
    let next : Bit_code.place =
      match width with
      | Static_width width -> { place with delta = place.delta + width }
      | Computed_width width ->
          let start = Bit_code.position cx builder span place in
          { anchor = Some (Bit_code.arithmetic cx builder span I64 Add start width); delta = 0 }
      | Rest -> Internal_error.at span "a field after the rest"
    in
    let onward walk = take (j + 1) next (viewed j place width walk) in
    match List.find_opt (fun window -> Bit_windows.last window = j) subject.windows with
    | None -> onward walk builder
    | Some window ->
        let start = { next with Bit_code.delta = next.delta - window.width } in
        present next (take_window cx subject window start walk onward) builder
  in
  take 0 { anchor = None; delta = 0 } { bound; values = Source_map.empty; views = [] } builder

(* [pattern] as its walk reads it, its length widened in [builder] where a
   place is computed at run time: where some width but the rest's, which
   is the subject's own length less its start, is not static. *)
let subject_of cx builder (pattern : Core_ir.bit_pattern) =
  let layout = pattern.layout in
  let fields =
    Array.of_list
      (List.map2
         (fun written named : Bit_code.field -> { written; named })
         layout.fields pattern.fields)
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
      Some (Bit_code.low_bits cx builder pattern.span ~from:I32 ~into:I64 pattern.length)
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
    | Integer integer -> Bit_code.integer_constant integer Exact.zero
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Function _ ->
        Internal_error.at (Core_name.var_span var) "a guard over bits gives other than an integer"
  in
  let failure : Bit_code.failure =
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
        Bit_code.append builder test.bindings;
        test.result
  in
  let test =
    Bit_code.block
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
  Bit_code.block
    (take_all { names; failure = None } patterns Core_map.empty (fun bound builder ->
         Bit_code.map_bindings builder (renamed bound);
         Bit_code.append builder body.bindings;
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
