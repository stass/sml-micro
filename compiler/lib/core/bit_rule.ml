(* Bit_rule: the bit patterns of each rule as code of the rule.

   A pattern's fields are taken in field order, in continuation-passing
   style: a check is a match on its [bool] whose [true] block holds all
   that follows and whose [false] block is the guard's failure, so
   nothing after a failed check runs.  [walk] is what the fields taken so
   far gave.  Entry points: [rule] and [program], at the end. *)

module Core_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Core_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Source_map = Map.Make (Value_var)

type taken = Every_field | Late_fields

(* A field's width: known before the match runs, an [i64] computed at run
   time, or the rest of the subject. *)
type width = Static_width of int | Computed_width of Core_ir.operand | Rest

(* The walk of one pattern *)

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
            Bit_code.compare_run cx builder loaded run (fun equal builder ->
                Bit_code.check cx builder span equal (each rest walk))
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
         | Rest -> Bit_code.rest_length cx builder span ~length view.place)

(* [k bound builder] once every field of [subject] from its first on that
   the rule reads is taken and every check of those fields beyond the
   length pattern has passed.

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
  take subject.first
    { anchor = None; delta = subject.start }
    { bound; values = subject.known; views = [] }
    builder

let size_names (field : Bit_pattern.field) =
  match field.format with
  | Bit_run { size = Some size; _ } -> Bit_size.names size
  | Bit_run { size = None; _ } | Bit_integer _ -> []

(* [pattern] as its walk reads it from the fields [taken] on, its length
   widened in [builder] where a place is computed at run time: where some
   width but the rest's, which is the subject's own length less its start,
   is not static. *)
let subject_of cx builder taken (pattern : Core_ir.bit_pattern) =
  let layout = pattern.layout in
  let fields =
    Array.of_list
      (List.map2
         (fun written named : Bit_code.field -> { written; named })
         layout.fields pattern.fields)
  in
  let first, start =
    match taken with
    | Every_field -> (0, 0)
    | Late_fields ->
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
  let read_by_sizes = List.concat_map size_names layout.fields in
  let has_value j =
    j >= first
    &&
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
  let windows = Bit_windows.divide layout ~has_value in
  { pattern; fields; first; start; known; windows; length64 }

(* [k bound builder] once the fields of each of [patterns], in turn, are
   taken. *)
let rec take_all cx taken patterns bound k builder =
  match patterns with
  | [] -> k bound builder
  | pattern :: rest ->
      take_fields cx
        (subject_of cx builder taken pattern)
        bound
        (fun bound -> take_all cx taken rest bound k)
        builder

(* The rule *)

(* [pattern] with [f] of each bit pattern in it, in the order written. *)
let rec map_bits f (pattern : Core_ir.pattern) : Core_ir.pattern =
  match pattern with
  | Pat_wildcard | Pat_constant _ | Pat_length _ -> pattern
  | Pat_constructor { constructor; payload } ->
      Pat_constructor { constructor; payload = List.map (map_bits f) payload }
  | Pat_bind { var; pattern } -> Pat_bind { var; pattern = map_bits f pattern }
  | Pat_bits bits -> f bits

let length_only ({ subject; layout; _ } : Core_ir.bit_pattern) : Core_ir.pattern =
  match Bit_test.lengths (Bit_test.read layout) with
  | Exactly length -> Pat_length { bound = Exactly length; subject }
  | At_least 0 -> Pat_wildcard
  | At_least length -> Pat_length { bound = At_least length; subject }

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
let guard_of names taken patterns (guard : Core_ir.guard option) given : Core_ir.guard =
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
      (take_all { names; failure = Some failure } taken patterns Core_map.empty (fun bound builder ->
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
    (take_all { names; failure = None } Every_field patterns Core_map.empty (fun bound builder ->
         Bit_code.map_bindings builder (renamed bound);
         Bit_code.append builder body.bindings;
         body.result))

(* [every_field] and [late_fields] make the bit patterns of [rule] itself
   code; those of the matches inside it stay.  [body] stands for the
   rule's block in the result, and [rule.body] says what that block reads
   of the patterns. *)

let every_field names (rule : Core_ir.rule) ~body : Core_ir.rule =
  match Core_tree.bit_patterns rule.patterns with
  | [] -> { rule with body }
  | bits -> (
      let patterns = List.map (map_bits length_only) rule.patterns in
      let tested (pattern : Core_ir.bit_pattern) =
        Bit_test.tested (Bit_test.read pattern.layout)
      in
      match rule.guard with
      | None when not (List.exists tested bits) ->
          { patterns; guard = None; body = body_of names bits body }
      | (None | Some _) as guard ->
          let guard = guard_of names Every_field bits guard (read_by rule.body bits) in
          { patterns; guard = Some guard; body })

(* [bits] with [f j named] in place of what each field [j] names. *)
let map_named f (bits : Core_ir.bit_pattern) = { bits with fields = List.mapi f bits.fields }

let static_fields (bits : Core_ir.bit_pattern) =
  Bit_test.static_fields (Bit_test.read bits.layout)

(* Whether [bits] has a field after its static ones that is not the rest
   of the subject. *)
let has_late (bits : Core_ir.bit_pattern) =
  match List.nth_opt bits.layout.fields (static_fields bits) with
  | None | Some { format = Bit_run { size = None; _ }; _ } -> false
  | Some { format = Bit_run { size = Some _; _ } | Bit_integer _; _ } -> true

(* [bits], which has late fields, with a variable for each binder of a
   static field that a size reads. *)
let sizes_named names (bits : Core_ir.bit_pattern) =
  let read = List.concat_map size_names bits.layout.fields in
  let static = static_fields bits in
  let name j (field : Bit_pattern.field) (named : Core_ir.bit_field) : Core_ir.bit_field =
    match (field.term, field.format, named) with
    | Bit_bind { var; ty = _ }, Bit_integer { signed; width; endian = _ }, No_leaf
      when j < static && List.exists (Value_var.equal var) read ->
        let leaf : Core_type.leaf = Integer (Bit_layout_check.field_integer ~signed ~width) in
        Value (Core_name.var names "size" leaf field.term_span)
    | ( (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _),
        (Bit_integer _ | Bit_run _),
        (No_leaf | Value _ | View _ | Pinned _) ) ->
        named
  in
  let fields = List.combine bits.layout.fields bits.fields in
  { bits with fields = List.mapi (fun j (field, named) -> name j field named) fields }

(* [rule] with the late fields of its bit patterns taken by its guard,
   which reads what sizes name of the static fields as the rule's guard
   reads any variable of its patterns. *)
let late_fields names (rule : Core_ir.rule) ~body : Core_ir.rule =
  let named (bits : Core_ir.bit_pattern) : Core_ir.pattern =
    Pat_bits (if has_late bits then sizes_named names bits else bits)
  in
  let patterns = List.map (map_bits named) rule.patterns in
  match List.filter has_late (Core_tree.bit_patterns patterns) with
  | [] -> { rule with patterns; body }
  | late ->
      let unnamed_where hidden bits =
        let static = static_fields bits in
        map_named
          (fun j named : Core_ir.bit_field -> if hidden ~static j then No_leaf else named)
          bits
      in
      let static_only bits : Core_ir.pattern =
        Pat_bits
          (if has_late bits then unnamed_where (fun ~static j -> j >= static) bits else bits)
      in
      let given =
        read_by rule.body (List.map (unnamed_where (fun ~static j -> j < static)) late)
      in
      {
        patterns = List.map (map_bits static_only) patterns;
        guard = Some (guard_of names Late_fields late rule.guard given);
        body;
      }

let expanded names taken rule ~body =
  match taken with
  | Every_field -> every_field names rule ~body
  | Late_fields -> late_fields names rule ~body

let rec bindings names taken = List.map (binding names taken)

and binding names taken (binding : Core_ir.binding) : Core_ir.binding =
  let computation =
    match binding.computation with
    | Match { subjects; rules } ->
        let expanded (rule : Core_ir.rule) = expanded names taken rule ~body:rule.body in
        Core_ir.Match { subjects; rules = List.map expanded rules }
    | ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Decide _
      | Region_block _ ) as other ->
        other
  in
  { binding with computation = Core_ir.map_sub_blocks (bindings names taken) computation }

let rule names taken rule ~body : Core_ir.rule =
  let inside (guard : Core_ir.guard) =
    { guard with test = { guard.test with bindings = bindings names taken guard.test.bindings } }
  in
  let rule = expanded names taken rule ~body in
  { rule with guard = Option.map inside rule.guard }

let program names taken (program : Core_ir.program) =
  let func (func : Core_ir.func) =
    Core_ir.updated func ~bindings:(bindings names taken func.body.bindings)
  in
  { program with functions = List.map func program.functions }
