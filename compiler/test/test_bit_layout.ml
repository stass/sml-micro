(* Tests of the layout check of bit syntax (Bit_layout_check) against the
   specification of bit syntax, its one oracle.

   The data is generated from the specification: every pattern and
   builder of its cases as source text, with its form, subject, the names
   in scope and the complete list of the specification's findings on it,
   and the verdict on every pairing of a form, a format and a term.  Each
   layout is parsed by the compiler's grammar and checked, and its
   findings must be exactly the specification's; the pairings must agree
   with the table.  Every layout is also read by the whole front end, a
   pattern as the pattern of a match and a builder as the argument of the
   build function of its destination.  A few diagnostics are compared
   whole, with their spans. *)

open Bit_layout_check

type record = {
  id : string;
  form : form;
  destination : string;
      (** a builder's destination as the specification names it, as
          [bytes_heap]; empty for a pattern *)
  scope : (string * scope_name) list;
  written_scope : (string * string * string option) list;
      (** each name in scope as the data writes it: its type's name and,
          for a constant, its value *)
  source : string;
  expected : string list;
  schedule : string list option;
      (** a pattern's size, start and end checks, each with its due field
          or [static], where the specification states them *)
}

let integer_type = function
  | "int" | "i32" -> Some (Integer Types.I32)
  | "i8" -> Some (Integer I8)
  | "i16" -> Some (Integer I16)
  | "i64" -> Some (Integer I64)
  | "u8" -> Some (Integer U8)
  | "u16" -> Some (Integer U16)
  | "u32" -> Some (Integer U32)
  | "u64" -> Some (Integer U64)
  | _ -> None

let name_type = function
  | "bytes" -> Byte_string
  | "bits" -> Bit_string
  | name -> Option.value (integer_type name) ~default:Other

let data = "bit_layouts.txt"

let empty =
  { id = ""; form = Pattern { subject = None }; destination = ""; scope = [];
    written_scope = []; source = ""; expected = []; schedule = None }

(* One line of the data read into the record being read. *)
let read_record_line current line =
  let rest_after prefix =
    let skip = String.length prefix in
    String.sub line skip (String.length line - skip)
  in
  let in_scope name ty constant =
    (name, { name_type = name_type ty; constant })
  in
  match String.split_on_char ' ' line with
  | [ "layout"; file; id ] -> { empty with id = file ^ "/" ^ id }
  | [ "form"; "pattern" ] -> { current with form = Pattern { subject = None } }
  | [ "form"; "builder"; destination ] ->
      { current with
        form = Builder { whole_bytes = destination <> "bits_in" };
        destination }
  | [ "subject"; subject ] ->
      let subject = if subject = "bits" then Subject_bits else Subject_bytes in
      { current with form = Pattern { subject = Some subject } }
  | [ "variable"; name; ty ] ->
      { current with
        scope = in_scope name ty None :: current.scope;
        written_scope = current.written_scope @ [ (name, ty, None) ] }
  | [ "constant"; name; ty; value ] ->
      let constant =
        if integer_type ty = None then None else Some (int_of_string value)
      in
      { current with
        scope = current.scope @ [ in_scope name ty constant ];
        written_scope = current.written_scope @ [ (name, ty, Some value) ] }
  | "source" :: _ -> { current with source = rest_after "source " }
  | "finding" :: _ ->
      { current with expected = rest_after "finding " :: current.expected }
  | [ "schedule" ] -> { current with schedule = Some [] }
  | "check" :: _ -> (
      match current.schedule with
      | Some checks ->
          { current with schedule = Some (rest_after "check " :: checks) }
      | None -> Alcotest.failf "%s: a check before its schedule" data)
  | _ -> Alcotest.failf "%s: unreadable line %S" data line

(* The records of the data, and its pairings. *)
let read path =
  let lines = In_channel.with_open_text path In_channel.input_lines in
  let step (records, pairs, current) line =
    match String.split_on_char ' ' line with
    | [ "end" ] -> (current :: records, pairs, empty)
    | [ "pair"; form; kind; term; verdict ] ->
        (records, (form, kind, term, verdict) :: pairs, current)
    | [ "reason"; _ ] -> (records, pairs, current)
    | _ -> (records, pairs, read_record_line current line)
  in
  let records, pairs, _ = List.fold_left step ([], [], empty) lines in
  (List.rev records, List.rev pairs)

(* The reasons of the specification's parse, as written there. *)
let spec_reasons () =
  In_channel.with_open_text data In_channel.input_lines
  |> List.filter_map (fun line ->
         match String.split_on_char ' ' line with
         | [ "reason"; reason ] -> Some reason
         | _ -> None)

(* The specification closes the set of reasons a parse gives, and the
   compiler's datatype of reasons names exactly that set: a reason the
   specification gains without a constructor fails here. *)
let reasons () =
  let constructors =
    Constructor.of_datatype Types.parse_failure_datatype
    |> List.map (fun (c : Constructor.t) ->
           String.uncapitalize_ascii c.name)
  in
  List.iter
    (fun (reason : Types.parse_reason) ->
      let con = Constructor.of_parse_reason reason in
      Alcotest.check Alcotest.bool
        "a reason's constructor is one of the datatype's" true
        (con.name = Types.parse_reason_name reason
        && List.exists (Constructor.equal con)
             (Constructor.of_datatype Types.parse_failure_datatype)))
    [ Literal; Length; Alignment ];
  Alcotest.check Alcotest.(list string)
    "the reasons" (List.sort compare (spec_reasons ()))
    (List.sort compare constructors)

(* The one value binding of [text], read by the compiler's grammar; any
   other reading fails the test naming [source]. *)
let only_binding source text =
  let unread what = Alcotest.failf "%s: %s" source what in
  match Parse.program ~path:"layout.sml" text with
  | Error error -> unread (Parse.describe error)
  | Ok [ { desc = Val { bindings = [ binding ]; _ }; _ } ] -> binding
  | Ok
      [
        {
          desc =
            ( Val _ | Fun _ | Type _ | Datatype _ | Datatype_replication _
            | Local _ | Structure _ | Open _ | Signature _ );
          _;
        };
      ]
  | Ok ([] | _ :: _ :: _) ->
      unread "not read as one value binding"

let bit_pattern source (pat : Ast.pat) =
  match pat.desc with
  | Pat_bits segments -> segments
  | Pat_wildcard | Pat_literal _ | Pat_name _ | Pat_con _ | Pat_op_con _
  | Pat_cons _ | Pat_tuple _ | Pat_list _ | Pat_record _ | Pat_constraint _
  | Pat_as _ ->
      Alcotest.failf "%s: not read as a bit pattern" source

let builder source (exp : Ast.exp) =
  match exp.desc with
  | Bits segments -> segments
  | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
  | List _ | Record _ | Let _ | Val_star _ | Apply _ | Infix _ | Constraint _
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ | Region _ | At _
  | Parse _ ->
      Alcotest.failf "%s: not read as a builder" source

(* A pattern's text read by the compiler's grammar, as the pattern of a
   [val]. *)
let pattern_of record =
  let { Ast.pattern; _ } =
    only_binding record.source ("val " ^ record.source ^ " = ()")
  in
  pattern

(* The layout check's verdict on a layout, read through the grammar of
   its form: a bit pattern as the pattern of a [val], a builder as its
   value. *)
let verdict record =
  let lookup name = List.assoc_opt name record.scope in
  let source = record.source in
  match record.form with
  | Pattern _ ->
      let pattern = pattern_of record in
      check record.form ~lookup ~span:pattern.span (bit_pattern source pattern)
  | Builder _ ->
      let { Ast.definition; _ } = only_binding source ("val _ = " ^ source) in
      check record.form ~lookup ~span:definition.span
        (builder source definition)

let findings record =
  match verdict record with Ok _ -> [] | Error findings -> findings

(* A finding as the specification keys it: the rule (for a refused
   pairing, its diagnostic's name is the rule's), the field and the name,
   "-" where unbound.  The specification states a literal outside [int] by
   the literal alone, with no field. *)
let key finding =
  let field = Option.fold ~none:"-" ~some:string_of_int finding.field in
  let name = Option.value finding.name ~default:"-" in
  String.concat " "
    (match finding.rule with
     | Segment_refused _ -> [ "segment_refused"; field; rule_name finding.rule ]
     | Size_literal_out_of_int -> [ rule_name finding.rule; "-"; name ]
     | Static_misaligned | Static_size_invalid | Static_end_beyond_int
     | Static_not_whole | Width_out_of_range | Little_endian_width
     | Unsized_not_last | Literal_out_of_field | Bytes_field_over_bits_subject
     | Max_not_constant | Binder_repeated | Pin_names_own_binder
     | Pin_not_in_scope | Pin_type_differs | Binder_shadows_integer_variable
     | Binder_reuses_other_integer_type | Size_forward_reference
     | Size_names_enclosing_variable | Size_names_non_integer
     | Term_type_differs ->
         [ rule_name finding.rule; field; name ])

(* Every layout of the specification's cases gets exactly the
   specification's findings. *)
let spec_layouts () =
  let records, _ = read data in
  let differs record =
    let got = List.sort_uniq compare (List.map key (findings record)) in
    let expected = List.sort_uniq compare record.expected in
    if got = expected then None
    else
      Some
        (Printf.sprintf "%s %s: specification [%s], compiler [%s]" record.id
           record.source
           (String.concat "; " expected)
           (String.concat "; " got))
  in
  Alcotest.check
    Alcotest.(list string)
    "layouts whose findings differ" []
    (List.filter_map differs records);
  Alcotest.check Alcotest.bool "the cases hold refused layouts" true
    (List.exists (fun r -> r.expected <> []) records)

(* A check as the specification keys it: the field, the check and the
   field it falls due at, or [static].  The specification's schedule
   holds the checks that read widths. *)
let check_key j ((check : check), due) =
  let due = match due with Static -> "static" | Due_at d -> string_of_int d in
  let key name = Some (Printf.sprintf "%d %s %s" j name due) in
  match check with
  | Size -> key "size"
  | Start -> key "start"
  | End -> key "end"
  | Presence | Content -> None

(* Every pattern of a case the specification accepts gets the
   specification's schedule: the same size, start and end checks, each
   static or due at the same field. *)
let spec_schedules () =
  let records, _ = read data in
  let scheduled =
    List.filter_map
      (fun record -> Option.map (fun s -> (record, s)) record.schedule)
      records
  in
  let differs (record, expected) =
    let count =
      List.length (bit_pattern record.source (pattern_of record))
    in
    let got =
      match verdict record with
      | Error _ -> [ "refused" ]
      | Ok schedule ->
          List.concat
            (List.init count (fun j ->
                 List.filter_map (check_key j) (checks schedule j)))
    in
    let got = List.sort compare got in
    let expected = List.sort compare expected in
    if got = expected then None
    else
      Some
        (Printf.sprintf "%s %s: specification [%s], compiler [%s]" record.id
           record.source
           (String.concat "; " expected)
           (String.concat "; " got))
  in
  Alcotest.check
    Alcotest.(list string)
    "patterns whose schedules differ" []
    (List.filter_map differs scheduled);
  Alcotest.check Alcotest.bool "the cases hold checks due at a field" true
    (List.exists
       (fun (_, checks) ->
         List.exists
           (fun c -> not (String.ends_with ~suffix:"static" c))
           checks)
       scheduled)

(* The static context reads a constant even where a binder of the pattern
   shadows it, and computes a size's left operand first, whatever its
   right holds: refused layouts keep their static findings. *)
let static_context () =
  let rules source constant =
    let record =
      { empty with
        id = "static context";
        scope = [ ("n", { name_type = Integer I32; constant = Some constant }) ];
        source }
    in
    List.map (fun finding -> rule_name finding.rule) (findings record)
  in
  let expect source constant expected =
    Alcotest.check Alcotest.(list string) source expected (rules source constant)
  in
  expect "<<n:u8, x:bits(n), y:u16le>>" 3
    [ "binder_reuses_other_integer_type"; "static_misaligned" ];
  expect "<<n:u8, x:bits(n)>>" (-1)
    [ "binder_reuses_other_integer_type"; "static_size_invalid" ];
  expect "<<x:bits((1 div 0) + 99999999999)>>" 0
    [ "size_literal_out_of_int"; "static_size_invalid" ]

let pairs () =
  let _, pairs = read data in
  let form = function "pattern" -> Pattern_form | _ -> Builder_form in
  let kind = function
    | "uint" -> Uint
    | "sint" -> Sint
    | "bytes" -> Bytes
    | "bits" -> Bits
    | _ -> Pad
  in
  let term = function
    | "name" -> Name
    | "skip" -> Skip
    | "literal" -> Literal
    | "word" -> Word
    | "real" -> Real
    | "char" -> Char
    | "pin" -> Pin
    | "expr" -> Expression
    | _ -> String
  in
  let differs (f, k, t, verdict) =
    let got =
      Option.fold ~none:"legal"
        ~some:(fun r -> rule_name (Segment_refused r))
        (pair_verdict (form f) (kind k) (term t))
    in
    if got = verdict then None
    else
      Some
        (Printf.sprintf "%s %s %s: specification %s, compiler %s" f k t
           verdict got)
  in
  Alcotest.check
    Alcotest.(list string)
    "pairings whose verdicts differ" []
    (List.filter_map differs pairs);
  Alcotest.check Alcotest.int "every pairing" (2 * 5 * 9) (List.length pairs)

(* A pattern layout as a program the whole front end reads: each constant
   a top-level [val], each variable a parameter of the function that holds
   the match, and the subject a parameter of the subject's type; a subject
   whose type is not known is a parameter of an inner function, whose one
   use passes it a [bytes] value, so that its type is still open when the
   pattern is typed.  The pattern stands in a pair with [true], so that the
   match has a rule after it that is never redundant. *)
let constant (name, ty, value) =
  match value with
  | None -> []
  | Some value ->
      let value =
        if String.starts_with ~prefix:"-" value then
          "~" ^ String.sub value 1 (String.length value - 1)
        else value
      in
      [ Printf.sprintf "val %s : %s = %s" name ty value ]

let parameter (name, ty, value) =
  match value with
  | None -> [ Printf.sprintf "(%s : %s)" name ty ]
  | Some _ -> []

let pattern_program record subject =
  let parameters =
    String.concat " " (List.concat_map parameter record.written_scope)
  in
  let the_match =
    Printf.sprintf
      "case (the_subject, true) of (%s, true) => () | (_, _) => ()"
      record.source
  in
  let test =
    match subject with
    | Some subject ->
        let ty = match subject with Subject_bytes -> "bytes" | Subject_bits -> "bits" in
        Printf.sprintf "fun the_test %s (the_subject : %s) = %s" parameters ty
          the_match
    | None ->
        Printf.sprintf
          "fun the_test %s (the_bytes : bytes) = let fun the_match \
           the_subject = %s in the_match the_bytes end"
          parameters the_match
  in
  String.concat "\n"
    (List.concat_map constant record.written_scope @ [ test ])

(* A builder layout as a program the whole front end reads: each constant
   a top-level [val], and the builder the argument of the build function of
   its destination, in a function whose parameters are the region or the
   writer, then each variable. *)
let builder_program record =
  let place, build =
    match record.destination with
    | "bytes_in" -> ("(the_region : region)", "Bytes.buildIn (the_region, ")
    | "bits_in" -> ("(the_region : region)", "Bits.buildIn (the_region, ")
    | "bytes_heap" -> ("()", "Bytes.buildHeap (")
    | "writer" -> ("(the_writer : Buffer.writer)", "Buffer.buildInto (the_writer, ")
    | other -> Alcotest.failf "%s: no destination %S" record.id other
  in
  let parameters =
    String.concat " " (place :: List.concat_map parameter record.written_scope)
  in
  String.concat "\n"
    (List.concat_map constant record.written_scope
    @ [ Printf.sprintf "fun the_test %s = %s%s)" parameters build record.source ])

(* The findings on a layout through the front end: none if the program
   types, the layout check's if typing refuses the layout.  The program is
   elaborated after the Basis, which binds the build functions. *)
let front_end_findings record text =
  let ast =
    match Parse.program ~path:"layout.sml" text with
    | Ok ast -> ast
    | Error error -> Alcotest.failf "%s: %s" record.id (Parse.describe error)
  in
  (* Any problem but the layout check's fails the test, whatever it is. *)
  match[@warning "-fragile-match"] Basis_fixture.closed ast with
  | Ok _ -> []
  | Error { problem = Bit_layout findings; _ } -> findings
  | Error error ->
      Alcotest.failf "%s: %s\n%s" record.id (Type_error.describe error) text

(* Every layout of the specification's cases, of each destination, gets
   exactly the specification's findings when the whole front end reads
   it. *)
let front_end_layouts () =
  let records, _ = read data in
  let differs record =
    let text =
      match record.form with
      | Builder _ -> builder_program record
      | Pattern { subject } -> pattern_program record subject
    in
    let got =
      List.sort_uniq compare (List.map key (front_end_findings record text))
    in
    let expected = List.sort_uniq compare record.expected in
    if got = expected then None
    else
      Some
        (Printf.sprintf "%s %s: specification [%s], front end [%s]" record.id
           record.source
           (String.concat "; " expected)
           (String.concat "; " got))
  in
  Alcotest.check
    Alcotest.(list string)
    "layouts whose findings differ" []
    (List.filter_map differs records);
  let refused form =
    List.exists (fun r -> r.expected <> [] && form r.form) records
  in
  Alcotest.check Alcotest.bool "the cases hold refused patterns" true
    (refused (function Pattern _ -> true | Builder _ -> false));
  Alcotest.check Alcotest.bool "the cases hold refused builders" true
    (refused (function Builder _ -> true | Pattern _ -> false));
  Alcotest.check
    Alcotest.(list string)
    "the destinations of the builders"
    [ "bits_in"; "bytes_heap"; "bytes_in"; "writer" ]
    (List.sort_uniq compare
       (List.filter_map
          (fun r ->
            match r.form with
            | Builder _ -> Some r.destination
            | Pattern _ -> None)
          records))

(* Diagnostics, whole, with where they point. *)
let diagnostic form scope source =
  let record =
    { id = "golden"; form; destination = ""; scope; written_scope = [];
      source; expected = []; schedule = None }
  in
  List.map (fun f -> Span.describe f.span ^ ": " ^ text f) (findings record)

let goldens () =
  let pattern = Pattern { subject = Some Subject_bytes } in
  let u8 = { name_type = Integer U8; constant = None } in
  let int = { name_type = Integer I32; constant = None } in
  Alcotest.check
    Alcotest.(list string)
    "a size naming an enclosing variable"
    [ "layout.sml:1:15: a size in a pattern reads an earlier field or a \
       constant, and `len` is neither: carry the length in an earlier field \
       of the same pattern, or check the length and slice the input before \
       the match" ]
    (diagnostic pattern [ ("len", int) ] "<<p:bytes(len)>>");
  Alcotest.check
    Alcotest.(list string)
    "a size reading a name twice, reported where it is first read"
    [ "layout.sml:1:15: a size reads `len`, which is bound by this field or \
       a later one" ]
    (diagnostic pattern [] "<<p:bytes(len + len), len:u8>>");
  Alcotest.check
    Alcotest.(list string)
    "a max that is no constant"
    [ "layout.sml:1:21: a `max` is a constant: an integer literal or a \
       top-level `val` of an integer type" ]
    (diagnostic pattern [ ("m", int) ] "<<p:bytes(4 max m)>>");
  let k = { name_type = Integer I32; constant = Some 1 } in
  Alcotest.check
    Alcotest.(list string)
    "a refused max bounds nothing, and the size is still checked"
    [ "layout.sml:1:21: a `max` is a constant: an integer literal or a \
       top-level `val` of an integer type";
      "layout.sml:1:32: the field must start on a byte boundary, and the \
       fields before it end off one" ]
    (diagnostic pattern [ ("k", k) ] "<<p:bits(3 max (k * 2)), x:u16le>>");
  Alcotest.check
    Alcotest.(list string)
    "a max literal outside int, refused at the literal"
    [ "layout.sml:1:21: a literal in a size or a `max` is an `int` literal, \
       and this one lies outside `int`" ]
    (diagnostic pattern [] "<<p:bytes(2 max 4294967296)>>");
  Alcotest.check
    Alcotest.(list string)
    "word, real and character literal terms on integer fields"
    [ "layout.sml:1:7: a word literal is unsigned, and this field is \
       signed: write an integer literal, as in `~1:i8`";
      "layout.sml:1:15: a real literal is no integer: write an integer \
       literal, as in `0x7E:u8`";
      "layout.sml:1:23: a character literal is a `char`, not an integer: \
       write its code as an integer literal, as in `0x61:u8` for `#\"a\"`" ]
    (diagnostic pattern [] "<<0w1:i8, 1.5:u8, #\"a\":u8>>");
  Alcotest.check
    Alcotest.(list string)
    "an integer binder that reuses a variable's name"
    [ "layout.sml:1:7: `magic` is an integer variable in scope, and a plain \
       name binds a new value: write ^magic to test the field against it, \
       or rename to bind a new value" ]
    (diagnostic pattern [ ("magic", u8) ] "<<magic:u8, rest:bytes>>");
  Alcotest.check
    Alcotest.(list string)
    "a pin in a builder, and a value not whole bytes"
    [ "layout.sml:1:11: a builder writes a variable as its plain name: \
       write `name`, not `^name`";
      "layout.sml:1:9: the value built is not whole bytes: add `pad` to the \
       next byte boundary, or build with `Bits.buildIn`" ]
    (diagnostic (Builder { whole_bytes = true }) [ ("n", u8) ]
       "<<^n:u8, 1:u1>>")

let () =
  Alcotest.run "bit_layout"
    [ ( "specification",
        [ Alcotest.test_case "every layout of the cases" `Quick spec_layouts;
          Alcotest.test_case "the schedule of every accepted pattern" `Quick
            spec_schedules;
          Alcotest.test_case "the static context of a refused layout" `Quick
            static_context;
          Alcotest.test_case "every pairing" `Quick pairs;
          Alcotest.test_case "the reasons of parse" `Quick reasons;
          Alcotest.test_case "every layout through the front end" `Quick
            front_end_layouts ] );
      ("diagnostics", [ Alcotest.test_case "goldens" `Quick goldens ]) ]
