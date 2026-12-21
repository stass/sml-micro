(* Bit_layout_check: the verdicts on a layout before anything runs.

   [check] reads the layout once into an array of segments, each with its
   kind, term and size, and computes the length of
   each field and the position before it in a layout's static context,
   where only constants have values: a field's length is known when its
   width or its size is, and a start, an end or a phase modulo a byte is
   known when every length before it is.  Each family of rules then gives its
   findings on one field, reading the layout and, where it needs them, the
   lengths and positions:
   pairings and formats, binders, pins and a builder's variables, the
   names of sizes, the [max] of a run, static sizes and static positions.
   Nothing here raises; [check] gathers the findings field by field, and
   the one finding on the layout as a whole last. *)

type name_type = Integer of Types.integer | Byte_string | Bit_string | Other
type scope_name = { name_type : name_type; constant : int option }
type subject = Subject_bytes | Subject_bits

type form =
  | Pattern of { subject : subject option }
  | Builder of { whole_bytes : bool }

type refusal =
  | Expression_in_pattern
  | Byte_string_literal
  | Literal_on_bytes_field
  | Pin_on_bytes_field
  | Pin_on_pad
  | Pad_takes_skip
  | Pin_in_builder
  | Skip_in_builder
  | Word_literal_on_signed_field
  | Real_literal_term
  | Char_literal_term

type rule =
  | Width_out_of_range
  | Little_endian_width
  | Unsized_not_last
  | Segment_refused of refusal
  | Literal_out_of_field
  | Bytes_field_over_bits_subject
  | Binder_repeated
  | Pin_names_own_binder
  | Pin_not_in_scope
  | Pin_type_differs
  | Binder_shadows_integer_variable
  | Binder_reuses_other_integer_type
  | Size_forward_reference
  | Size_names_enclosing_variable
  | Size_names_non_integer
  | Term_type_differs
  | Static_size_invalid
  | Static_misaligned
  | Static_end_beyond_int
  | Static_not_whole
  | Max_not_constant
  | Size_literal_out_of_int

type finding = {
  rule : rule;
  field : int option;
  name : string option;
  span : Span.t;
}

type form_kind = Pattern_form | Builder_form
type segment_kind = Uint | Sint | Bytes | Bits | Pad
type term_kind =
  | Name
  | Skip
  | Literal
  | Word
  | Real
  | Char
  | Pin
  | Expression
  | String

(* ------------------------------------------------------------ pairings *)

(* In a pattern a term is a binder, [_], a literal or a pin; in a builder a
   variable, a parenthesized expression or a literal, and [_] only with
   [pad], which takes nothing else.  A literal is of an integer field: an
   integer literal, or a word literal on an unsigned one. *)
let pair_verdict form kind term =
  match (form, term) with
  | _, String -> Some Byte_string_literal
  | _, (Literal | Word | Real | Char) -> (
      match (kind, term) with
      | Pad, _ -> Some Pad_takes_skip
      | (Bytes | Bits), _ -> Some Literal_on_bytes_field
      | Sint, Word -> Some Word_literal_on_signed_field
      | (Uint | Sint), Real -> Some Real_literal_term
      | (Uint | Sint), Char -> Some Char_literal_term
      | (Uint | Sint), (Literal | Word) -> None
      | (Uint | Sint), (Name | Skip | Pin | Expression | String) -> None)
  | Pattern_form, Expression -> Some Expression_in_pattern
  | Pattern_form, Skip -> None
  | Pattern_form, Name -> if kind = Pad then Some Pad_takes_skip else None
  | Pattern_form, Pin -> (
      match kind with
      | Uint | Sint -> None
      | Bytes | Bits -> Some Pin_on_bytes_field
      | Pad -> Some Pin_on_pad)
  | Builder_form, (Name | Expression) ->
      if kind = Pad then Some Pad_takes_skip else None
  | Builder_form, Pin -> Some Pin_in_builder
  | Builder_form, Skip -> if kind = Pad then None else Some Skip_in_builder

(* -------------------------------------------------------- size values *)

(* [int] is 32-bit two's complement. *)
let int_min = -(1 lsl 31)
let int_max = (1 lsl 31) - 1
let byte_bits = 8
let widest_field = 64

(* A size's value in the static context: known, failed (an overflow or a
   division by zero, as a run would fault), or unknown because it reads a
   name that is no constant or a literal outside [int], which has no
   value. *)
type value = Known of int | Failed | Unknown

let in_int v = if v < int_min || v > int_max then Failed else Known v

(* A size literal is an [int] literal: its value where it fits [int], from
   [~2147483648] to [2147483647]. *)
let int_literal ~negative ~magnitude =
  let limit = Int64.of_int (if negative then -int_min else int_max) in
  if Int64.unsigned_compare magnitude limit > 0 then None
  else
    let v = Int64.to_int magnitude in
    Some (if negative then -v else v)

(* div and mod floor: the quotient rounds down, the remainder takes the
   divisor's sign. *)
let floor_div x y =
  if x mod y <> 0 && (x < 0) <> (y < 0) then (x / y) - 1 else x / y

let floor_mod x y =
  let r = x mod y in
  if r <> 0 && (r < 0) <> (y < 0) then r + y else r

(* The operands are evaluated left to right, and the first failure is the
   operation's. *)
let rec evaluate constant (s : Ast.size) =
  match s.desc with
  | Size_literal { negative; magnitude } -> (
      match int_literal ~negative ~magnitude with
      | Some v -> Known v
      | None -> Unknown)
  | Size_name name -> (
      match constant name with Some v -> in_int v | None -> Unknown)
  | Size_operation { operator; left; right } -> (
      match evaluate constant left with
      | (Failed | Unknown) as left -> left
      | Known x -> (
          match evaluate constant right with
          | (Failed | Unknown) as right -> right
          | Known y -> (
              match operator with
              | Size_add -> in_int (x + y)
              | Size_sub -> in_int (x - y)
              | Size_mul -> in_int (x * y)
              | Size_div -> if y = 0 then Failed else in_int (floor_div x y)
              | Size_mod -> if y = 0 then Failed else in_int (floor_mod x y))))

(* The names a size reads, each with where it is written, in the order
   they are written. *)
let rec size_names (s : Ast.size) acc =
  match s.desc with
  | Size_literal _ -> acc
  | Size_name name -> (name, s.span) :: acc
  | Size_operation { left; right; _ } -> size_names left (size_names right acc)

(* Where each literal of a size that lies outside [int] is written, in
   the order they are written. *)
let rec literals_out_of_int (s : Ast.size) acc =
  match s.desc with
  | Size_literal { negative; magnitude } ->
      if int_literal ~negative ~magnitude = None then s.span :: acc else acc
  | Size_name _ -> acc
  | Size_operation { left; right; _ } ->
      literals_out_of_int left (literals_out_of_int right acc)

(* Each name a size reads once, where it is first written. *)
let first_reads names =
  let keep kept ((name, _) as read) =
    if List.mem_assoc name kept then kept else read :: kept
  in
  List.rev (List.fold_left keep [] names)

(* ------------------------------------------------------------ segments *)

(* One segment as the rules read it. *)
type segment = {
  kind : segment_kind;
  width : int;  (** an integer field's width, 0 for any other *)
  little_endian : bool;
  term : term_kind;
  term_name : string option;  (** a binder's, variable's or pin's name *)
  literal : (bool * Int64.t) option;
      (** an integer or word literal's sign and magnitude *)
  size : Ast.size option;
  max : Ast.size option;
  term_span : Span.t;
  format_span : Span.t;
}

let segment (s : _ Ast.segment) =
  let kind, width, little_endian, size, max =
    match s.format.desc with
    | Integer_format { signed; width; endian } ->
        let kind = if signed then Sint else Uint in
        (kind, width, endian = Ast.Little_endian, None, None)
    | Run_format { run; size; max } ->
        let kind =
          match run with
          | Bytes_run -> Bytes
          | Bits_run -> Bits
          | Pad_run -> Pad
        in
        (kind, 0, false, size, max)
  in
  let term, term_name, literal =
    match s.term.desc with
    | Term_name name -> (Name, Some name, None)
    | Term_skip -> (Skip, None, None)
    | Term_literal (Integer_term { negative; magnitude }) ->
        (Literal, None, Some (negative, magnitude))
    | Term_literal (Word_term magnitude) -> (Word, None, Some (false, magnitude))
    | Term_literal (Real_term _) -> (Real, None, None)
    | Term_literal (Char_term _) -> (Char, None, None)
    | Term_pin name -> (Pin, Some name, None)
    | Term_expression _ -> (Expression, None, None)
    | Term_string -> (String, None, None)
  in
  { kind; width; little_endian; term; term_name; literal; size; max;
    term_span = s.term.span; format_span = s.format.span }

let is_integer s =
  match s.kind with Uint | Sint -> true | Bytes | Bits | Pad -> false

let unsized s =
  (match s.kind with Bytes | Bits -> true | Uint | Sint | Pad -> false)
  && s.size = None

(* The type a field binds: an integer field the smallest of 8, 16, 32 and
   64 bits that holds its width, with its signedness. *)
let binds s =
  match s.kind with
  | Uint | Sint ->
      let signed = s.kind = Sint in
      let pick (bits, unsigned, signed_type) =
        if s.width <= bits then Some (if signed then signed_type else unsigned)
        else None
      in
      List.find_map pick
        [ (8, Types.U8, Types.I8); (16, U16, I16); (32, U32, I32);
          (64, U64, I64) ]
      |> Option.map (fun integer -> Integer integer)
  | Bytes -> Some Byte_string
  | Bits -> Some Bit_string
  | Pad -> None

(* A literal outside its field: below the least or above the greatest
   value of the field's width and signedness.  A width outside 1 to 64 is
   its own finding. *)
let literal_outside s =
  match s.literal with
  | Some (negative, magnitude)
    when is_integer s && s.width >= 1 && s.width <= widest_field ->
      let above limit = Int64.unsigned_compare magnitude limit in
      if s.kind = Uint then
        (negative && magnitude <> 0L)
        || (s.width < 64
            && (not negative)
            && above (Int64.shift_left 1L s.width) >= 0)
      else
        let half = Int64.shift_left 1L (s.width - 1) in
        if negative then above half > 0 else above half >= 0
  | Some _ | None -> false

(* ------------------------------------------------------------- layouts *)

(* A layout as every rule reads it: its segments, its form and the names
   in scope around it. *)
type layout = {
  segs : segment array;
  form_kind : form_kind;
  subject : subject option;
  whole_bytes : bool;
  lookup : string -> scope_name option;
}

let read_layout form ~lookup segments =
  let segs = Array.of_list (List.map segment segments) in
  match form with
  | Pattern { subject } ->
      { segs; form_kind = Pattern_form; subject;
        whole_bytes = false; lookup }
  | Builder { whole_bytes } ->
      { segs; form_kind = Builder_form; subject = None;
        whole_bytes; lookup }

let is_pattern layout = layout.form_kind = Pattern_form

let count layout = Array.length layout.segs

(* The fields of a layout, counted from 0. *)
let fields layout = List.init (count layout) Fun.id
let is_last layout j = j = count layout - 1

let is_integer_type = function
  | Integer _ -> true
  | Byte_string | Bit_string | Other -> false

(* A constant is a top-level val of an integer type. *)
let constant layout name =
  Option.bind (layout.lookup name) (fun { name_type; constant } ->
      if is_integer_type name_type then constant else None)

let scope_type layout name =
  Option.map (fun n -> n.name_type) (layout.lookup name)

let binder layout j =
  let s = layout.segs.(j) in
  if is_pattern layout && s.term = Name then s.term_name else None

let binder_fields layout name =
  List.filter (fun j -> binder layout j = Some name) (fields layout)

(* A finding on field [j], and one on field [j] about [name]. *)
let on_field j rule span = { rule; field = Some j; name = None; span }

let on_name j name rule span =
  { rule; field = Some j; name = Some name; span }

let only_if condition finding = if condition then [ finding ] else []

(* --------------------------------------------------- static context *)

(* The bound a run's [max] gives, and where a [max] that is no constant is
   written.  A [max] is a constant in both forms: an integer literal, or
   the name of a constant that no binder of the pattern shadows ([lookup]
   gives the innermost name, so a variable in scope that shadows a
   constant is no constant).  A literal outside [int] is refused at the
   literal and bounds nothing. *)
type bound = Unbounded | Bounded of int | Bound_not_constant of Span.t

let bound layout s =
  match s.max with
  | None -> Unbounded
  | Some ({ desc = Size_literal { negative; magnitude }; _ } : Ast.size) ->
      (match int_literal ~negative ~magnitude with
       | Some m -> Bounded m
       | None -> Unbounded)
  | Some { desc = Size_name name; span } -> (
      match constant layout name with
      | Some m when binder_fields layout name = [] -> Bounded m
      | Some _ | None -> Bound_not_constant span)
  | Some { desc = Size_operation _; span } -> Bound_not_constant span

(* A size is dynamic when it reads a name that is no constant; a builder's
   unsized operand has a dynamic length. *)
let dynamic layout s =
  let no_constant (name, _) = constant layout name = None in
  (match s.size with
   | Some size -> List.exists no_constant (size_names size [])
   | None -> false)
  || ((not (is_pattern layout)) && unsized s)

(* A field's length in bits in the static context: known; a static size
   that is not valid, negative, above its [max] or failing in [int], with
   where it is written; or unknown. *)
type length = Length of int | Invalid_size of Span.t | Length_unknown

(* A run's length from its [size], at most [max] where it has one. *)
let run_length layout s (size : Ast.size) ~max =
  let within v =
    v >= 0 && Option.fold ~none:true ~some:(fun m -> v <= m) max
  in
  let bits_per_unit = if s.kind = Bytes then byte_bits else 1 in
  match evaluate (constant layout) size with
  | Known v when within v -> Length (v * bits_per_unit)
  | Known _ | Failed ->
      if dynamic layout s then Length_unknown else Invalid_size size.span
  | Unknown -> Length_unknown

let length layout s =
  if is_integer s then Length s.width
  else
    match s.size with
    | None -> Length_unknown
    | Some size -> (
        match bound layout s with
        | Bounded m -> run_length layout s size ~max:(Some m)
        | Unbounded | Bound_not_constant _ ->
            (* A refused [max] bounds nothing: the size is still checked. *)
            run_length layout s size ~max:None)

let known = function
  | Length n -> Some n
  | Invalid_size _ | Length_unknown -> None

(* Where a field starts in bits and its phase modulo a byte, where
   known. *)
type position = { start : int option; phase : int option }

let origin = { start = Some 0; phase = Some 0 }
let off_byte at = Option.fold ~none:false ~some:(fun p -> p <> 0) at.phase

(* The position after field [j], from the one before it.  A phase reads
   only the integer, bits and pad fields, since a bytes field holds whole
   bytes. *)
let advance layout lengths j at =
  let n = known lengths.(j) in
  let start = Option.bind at.start (fun a -> Option.map (( + ) a) n) in
  let phase =
    if layout.segs.(j).kind = Bytes then at.phase
    else
      Option.bind at.phase (fun p ->
          Option.map (fun n -> (p + n) mod byte_bits) n)
  in
  { start; phase }

(* The position before each field, and after the last. *)
let positions layout lengths =
  let step (at, reached) j = (advance layout lengths j at, at :: reached) in
  let after, before = List.fold_left step (origin, []) (fields layout) in
  Array.of_list (List.rev (after :: before))

(* ------------------------------------------------------------- rules *)

(* Formats and pairings. *)
let format_findings layout j =
  let s = layout.segs.(j) in
  let refused =
    match pair_verdict layout.form_kind s.kind s.term with
    | Some refusal -> [ on_field j (Segment_refused refusal) s.term_span ]
    | None -> []
  in
  List.concat
    [ only_if
        (is_integer s && (s.width < 1 || s.width > widest_field))
        (on_field j Width_out_of_range s.format_span);
      only_if
        (s.little_endian && s.width mod byte_bits <> 0)
        (on_field j Little_endian_width s.format_span);
      only_if
        (is_pattern layout && unsized s && not (is_last layout j))
        (on_field j Unsized_not_last s.format_span);
      refused;
      only_if
        (literal_outside s)
        (on_field j Literal_out_of_field s.term_span);
      only_if
        (layout.subject = Some Subject_bits && s.kind = Bytes)
        (on_field j Bytes_field_over_bits_subject s.format_span) ]

(* A pattern's binder: bound once, and an integer binder neither the name
   of an integer variable in scope of its type nor of another. *)
let binder_findings layout j =
  match binder layout j with
  | None -> []
  | Some name ->
      let s = layout.segs.(j) in
      let report rule = [ on_name j name rule s.term_span ] in
      let earlier = List.filter (fun i -> i < j) (binder_fields layout name) in
      let in_scope = scope_type layout name and field_type = binds s in
      List.concat
        [ (if earlier <> [] then report Binder_repeated else []);
          (if not (is_integer s) || field_type = None then []
           else if in_scope = field_type
           then report Binder_shadows_integer_variable
           else if Option.fold ~none:false ~some:is_integer_type in_scope
           then report Binder_reuses_other_integer_type
           else []) ]

(* Two types that are both known and not the same. *)
let differs t u =
  match (t, u) with Some t, Some u -> t <> u | None, _ | _, None -> false

(* A pin names a name in scope, of the type its field binds, and no
   binder of its own pattern; a builder's variable has the type its field
   takes. *)
let term_findings layout j =
  let s = layout.segs.(j) in
  let report name rule = [ on_name j name rule s.term_span ] in
  match (s.term, s.term_name) with
  | Pin, Some name ->
      let in_scope = scope_type layout name in
      if binder_fields layout name <> [] then report name Pin_names_own_binder
      else if in_scope = None then report name Pin_not_in_scope
      else if differs in_scope (binds s) then report name Pin_type_differs
      else []
  | Name, Some name ->
      if (not (is_pattern layout)) && differs (scope_type layout name) (binds s)
      then report name Term_type_differs
      else []
  | (Name | Pin | Skip | Literal | Word | Real | Char | Expression | String), _
    ->
      []

(* The names of sizes: in a pattern an earlier binder or a constant, and
   in both forms an integer.  A name read twice is reported once, where it
   is first written. *)
let size_name_findings layout j =
  let s = layout.segs.(j) in
  let reads =
    match s.size with
    | Some size -> first_reads (size_names size [])
    | None -> []
  in
  let read_findings (name, span) =
    let binders = binder_fields layout name in
    let report rule = on_name j name rule span in
    let non_integer_binder =
      List.exists (fun b -> not (is_integer layout.segs.(b))) binders
    in
    let non_integer_variable =
      (not (is_pattern layout))
      && Option.fold ~none:false
           ~some:(fun t -> not (is_integer_type t))
           (scope_type layout name)
    in
    List.concat
      [ only_if
          (List.exists (fun b -> b >= j) binders)
          (report Size_forward_reference);
        only_if
          (is_pattern layout && binders = [] && constant layout name = None)
          (report Size_names_enclosing_variable);
        only_if
          (non_integer_binder || non_integer_variable)
          (report Size_names_non_integer) ]
  in
  List.concat_map read_findings reads

(* A run's [max] is a constant. *)
let max_findings layout j =
  match bound layout layout.segs.(j) with
  | Bound_not_constant span -> [ on_field j Max_not_constant span ]
  | Unbounded | Bounded _ -> []

(* Every literal of a size or a [max] fits [int], whether or not the size
   is static. *)
let size_literal_findings layout j =
  let s = layout.segs.(j) in
  List.filter_map Fun.id [ s.size; s.max ]
  |> List.concat_map (fun size -> literals_out_of_int size [])
  |> List.map (on_field j Size_literal_out_of_int)

(* A static size is valid. *)
let size_findings lengths j =
  match lengths.(j) with
  | Invalid_size span -> [ on_field j Static_size_invalid span ]
  | Length _ | Length_unknown -> []

(* A field read or written at an address starts on a byte boundary, and
   every field with an end ends within [int]; a pattern's last unsized
   field takes the rest of the subject and has no end of its own. *)
let position_findings layout lengths positions j =
  let s = layout.segs.(j) in
  let at = positions.(j) in
  let has_start = (is_integer s && s.little_endian) || s.kind = Bytes in
  let has_end = not (is_pattern layout && unsized s && is_last layout j) in
  let beyond_int =
    match (at.start, known lengths.(j)) with
    | Some start, Some n -> start + n > int_max
    | None, _ | _, None -> false
  in
  List.concat
    [ only_if
        (has_start && off_byte at)
        (on_field j Static_misaligned s.format_span);
      only_if
        (has_end && beyond_int)
        (on_field j Static_end_beyond_int s.format_span) ]

(* A value built for a destination of whole bytes ends on a byte
   boundary. *)
let whole_findings layout positions ~span =
  only_if
    (layout.whole_bytes && off_byte positions.(count layout))
    { rule = Static_not_whole; field = None; name = None; span }

(* ------------------------------------------------------------- check *)

let check form ~lookup ~span segments =
  let layout = read_layout form ~lookup segments in
  let lengths = Array.map (length layout) layout.segs in
  let positions = positions layout lengths in
  let field_findings j =
    List.concat
      [ format_findings layout j;
        binder_findings layout j;
        term_findings layout j;
        size_name_findings layout j;
        max_findings layout j;
        size_literal_findings layout j;
        size_findings lengths j;
        position_findings layout lengths positions j ]
  in
  List.concat_map field_findings (fields layout)
  @ whole_findings layout positions ~span

let field_type segment_written =
  let s = segment segment_written in
  if is_integer s && (s.width < 1 || s.width > widest_field) then None
  else
    Option.map
      (fun name_type ->
        let builtin : Types.builtin =
          match name_type with
          | Integer integer -> Integer integer
          | Byte_string -> Bytes
          | Bit_string -> Bits
          | Other -> Internal_error.unlocated "a field that binds no type"
        in
        Types.constructed (Builtin builtin) [])
      (binds s)

(* ------------------------------------------------------- diagnostics *)

let refusal_name = function
  | Expression_in_pattern -> "expression_in_pattern"
  | Byte_string_literal -> "byte_string_literal"
  | Literal_on_bytes_field -> "literal_on_bytes_field"
  | Pin_on_bytes_field -> "pin_on_bytes_field"
  | Pin_on_pad -> "pin_on_pad"
  | Pad_takes_skip -> "pad_takes_skip"
  | Pin_in_builder -> "pin_in_builder"
  | Skip_in_builder -> "skip_in_builder"
  | Word_literal_on_signed_field -> "word_literal_on_signed_field"
  | Real_literal_term -> "real_literal_term"
  | Char_literal_term -> "char_literal_term"

let rule_name = function
  | Width_out_of_range -> "width_out_of_range"
  | Little_endian_width -> "little_endian_width"
  | Unsized_not_last -> "unsized_not_last"
  | Segment_refused refusal -> refusal_name refusal
  | Literal_out_of_field -> "literal_out_of_field"
  | Bytes_field_over_bits_subject -> "bytes_field_over_bits_subject"
  | Binder_repeated -> "binder_repeated"
  | Pin_names_own_binder -> "pin_names_own_binder"
  | Pin_not_in_scope -> "pin_not_in_scope"
  | Pin_type_differs -> "pin_type_differs"
  | Binder_shadows_integer_variable -> "binder_shadows_integer_variable"
  | Binder_reuses_other_integer_type -> "binder_reuses_other_integer_type"
  | Size_forward_reference -> "size_forward_reference"
  | Size_names_enclosing_variable -> "size_names_enclosing_variable"
  | Size_names_non_integer -> "size_names_non_integer"
  | Term_type_differs -> "term_type_differs"
  | Static_size_invalid -> "static_size_invalid"
  | Static_misaligned -> "static_misaligned"
  | Static_end_beyond_int -> "static_end_beyond_int"
  | Static_not_whole -> "static_not_whole"
  | Max_not_constant -> "max_not_constant"
  | Size_literal_out_of_int -> "size_literal_out_of_int"

let refusal_text = function
  | Expression_in_pattern ->
      "a pattern holds no expression: test a field with an integer literal \
       or a pin `^name`, or bind it and compare in the clause body"
  | Byte_string_literal ->
      "a byte-string literal is no term: in a builder write it in \
       parentheses, `(\"...\"):bytes(n)`; in a pattern use integer fields \
       with literals, or bind the field and compare it in the clause body"
  | Literal_on_bytes_field ->
      "a literal is the term of an integer field: write the bytes as \
       integer fields, or bind the field and compare it in the clause body"
  | Pin_on_bytes_field ->
      "a pin is the term of an integer field: bind the `bytes` or `bits` \
       field and compare it in the clause body"
  | Pin_on_pad ->
      "`pad` takes only `_`: to test the bits, make the field an integer \
       field of up to 64 bits, which takes the pin, or bind a wider run as \
       `bits` and compare it in the clause body"
  | Pad_takes_skip ->
      "`pad` takes only `_`: its bits carry nothing; a field that must be \
       zero is `0:uN`"
  | Pin_in_builder ->
      "a builder writes a variable as its plain name: write `name`, not \
       `^name`"
  | Skip_in_builder ->
      "a builder writes every field it names: `_` stands only with `pad`, \
       which writes zeros"
  | Word_literal_on_signed_field ->
      "a word literal is unsigned, and this field is signed: write an \
       integer literal, as in `~1:i8`"
  | Real_literal_term ->
      "a real literal is no integer: write an integer literal, as in \
       `0x7E:u8`"
  | Char_literal_term ->
      "a character literal is a `char`, not an integer: write its code as \
       an integer literal, as in `0x61:u8` for `#\"a\"`"

let text finding =
  let name = Option.value finding.name ~default:"" in
  match finding.rule with
  | Segment_refused refusal -> refusal_text refusal
  | Width_out_of_range ->
      "an integer field is 1 to 64 bits wide; a wider run is `bits(n)`"
  | Little_endian_width ->
      "a little-endian field is a whole number of bytes wide, such as \
       `u16le`"
  | Unsized_not_last ->
      "a field with no size takes the rest of the subject, so it is the \
       last segment of a pattern: give it a size"
  | Literal_out_of_field ->
      "the literal lies outside the values of its field's width and \
       signedness"
  | Bytes_field_over_bits_subject ->
      "a `bytes` field needs a `bytes` subject: match the `bytes` value the \
       bits were cut from, in one pattern, or use `bits(8 * n)` and make \
       bytes of it with a build, which copies.  Unlike Erlang, a `bytes` \
       value is always whole bytes, so every consumer takes it as an \
       address and a count with no alignment test"
  | Binder_repeated ->
      Printf.sprintf
        "`%s` is bound twice: bind both fields and compare them in the \
         clause body"
        name
  | Pin_names_own_binder ->
      Printf.sprintf
        "`^%s` names a binder of its own pattern: bind both fields and \
         compare them in the clause body"
        name
  | Pin_not_in_scope ->
      Printf.sprintf "`^%s` names no variable or constant in scope" name
  | Pin_type_differs ->
      Printf.sprintf
        "`^%s` has another type than the field binds: bind the converted \
         value to a new name outside the pattern and pin that, or change \
         the field's format"
        name
  | Binder_shadows_integer_variable ->
      Printf.sprintf
        "`%s` is an integer variable in scope, and a plain name binds a new \
         value: write ^%s to test the field against it, or rename to bind a \
         new value"
        name name
  | Binder_reuses_other_integer_type ->
      Printf.sprintf
        "`%s` is an integer variable in scope of another type than the \
         field binds: bind the converted value to a new name outside the \
         pattern and pin that, or rename the binder"
        name
  | Size_forward_reference ->
      Printf.sprintf
        "a size reads `%s`, which is bound by this field or a later one" name
  | Size_names_enclosing_variable ->
      Printf.sprintf
        "a size in a pattern reads an earlier field or a constant, and `%s` \
         is neither: carry the length in an earlier field of the same \
         pattern, or check the length and slice the input before the match"
        name
  | Size_names_non_integer ->
      Printf.sprintf "a size reads `%s`, which is not an integer" name
  | Term_type_differs ->
      Printf.sprintf
        "`%s` has another type than the field takes: convert it, as in \
         `(U16.fromInt n)`"
        name
  | Static_size_invalid ->
      "the size is negative, above its `max`, or cannot be computed in `int`"
  | Static_misaligned ->
      "the field must start on a byte boundary, and the fields before it \
       end off one"
  | Static_end_beyond_int -> "the field ends beyond the largest `int`"
  | Static_not_whole ->
      "the value built is not whole bytes: add `pad` to the next byte \
       boundary, or build with `Bits.buildIn`"
  | Max_not_constant ->
      "a `max` is a constant: an integer literal or a top-level `val` of an \
       integer type"
  | Size_literal_out_of_int ->
      "a literal in a size or a `max` is an `int` literal, and this one lies \
       outside `int`"
