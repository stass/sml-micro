(* Bit_rule: the bit patterns of each rule as code of the rule.

   A pattern's fields are taken in field order, in continuation-passing
   style: a check is a match on its [bool] whose [true] block holds all
   that follows and whose [false] block is the guard's failure, so
   nothing after a failed check runs.  [walk] is what the fields taken so
   far gave.  Entry points: [rule] and [program], at the end. *)

open Bit_fields

type taken = Every_field | Late_fields

(* [k walk builder] once [window], which starts at [start], is loaded, in
   one step, each field it holds bound, and each run of adjacent literal
   and pin fields compared with what its fields require as one value. *)
let take_window cx subject (window : Bit_windows.t) start walk k builder =
  let loaded = load cx subject builder window start in
  let rec each members walk builder =
    match members with
    | [] -> k walk builder
    | ((j, distance) as first) :: rest -> (
        let field = subject.fields.(j) in
        let span = field.written.term_span in
        match field.written.term with
        | Bit_literal _ | Bit_pin _ ->
            let run, rest = run_after subject j rest in
            let run =
              List.map (fun (j, distance) -> (subject.fields.(j), distance)) (first :: run)
            in
            Bit_code.compare_run cx builder loaded run (fun equal builder ->
                Bit_code.check cx builder span equal (each rest walk))
        | Bit_bind _ -> each rest (bind cx subject builder loaded ~distance j walk) builder
        | Bit_skip -> Internal_error.at span "a field of a window with no value")
  in
  each window.fields walk builder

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
    if starts_checked j then aligned cx subject place k builder else k builder
  in
  let finish walk builder = k (with_views cx builder subject walk) builder in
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
              present place (finish (viewed subject j place Rest walk)) builder
          | None, Bit_run { size = Some _; _ } ->
              computed_width cx subject walk j
                (fun walk width -> taken j place (Computed_width width) walk)
                builder
          | None, Bit_integer _ ->
              Internal_error.at span "an integer field of no static width")
        builder
  (* Field [j] at [place], of [width]: the window it ends loaded, its view
     noted, then the next field. *)
  and taken j (place : Bit_code.place) width walk builder =
    let next = after cx builder subject place width in
    let onward walk = take (j + 1) next (viewed subject j place width walk) in
    match List.find_opt (fun window -> Bit_windows.last window = j) subject.windows with
    | None -> onward walk builder
    | Some window ->
        let start = { next with Bit_code.delta = next.delta - window.width } in
        present next (take_window cx subject window start walk onward) builder
  in
  take subject.first
    { anchor = None; delta = subject.start }
    { bound; values = subject.known; sizes = []; views = [] }
    builder

(* [k bound builder] once the fields of each of [patterns], in turn, are
   taken. *)
let rec take_all cx taken patterns bound k builder =
  match patterns with
  | [] -> k bound builder
  | pattern :: rest ->
      take_fields cx
        (subject_of cx builder ~late:(taken = Late_fields) pattern)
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

(* The guard that takes the fields of [patterns], makes their checks and
   runs [guard]; it gives what [guard] gives, then [given], variables of
   [patterns]. *)
let guard_of names taken patterns (guard : Core_ir.guard option) given : Core_ir.guard =
  let own = Option.fold ~none:[] ~some:(fun (guard : Core_ir.guard) -> guard.gives) guard in
  let gives = own @ given in
  let unread var : Core_ir.operand =
    match Core_name.var_type var with
    | Integer integer -> Bit_code.integer_constant integer Exact.zero
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
    | Writer | Function _ ->
        Internal_error.at (Core_name.var_span var) "a guard over bits gives other than an integer"
  in
  let failure : Bit_code.failure =
    {
      leaves = Bool :: List.map Core_name.var_type gives;
      failed = (fun _ -> Constant (Bool false) :: List.map unread gives);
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
      (take_all (Bit_code.guarding names failure) taken patterns Core_map.empty (fun bound builder ->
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
    (take_all (Bit_code.unchecked names) Every_field patterns Core_map.empty (fun bound builder ->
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
      | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Decide _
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
