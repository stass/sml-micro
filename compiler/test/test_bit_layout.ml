(* Tests of the layout check of bit syntax (Bit_layout_check) against the
   specification of bit syntax, its one oracle.

   The data is generated from the specification: every pattern and
   builder of its cases as source text, with its form, subject, the names
   in scope and the complete list of the specification's findings on it,
   and the verdict on every pairing of a form, a format and a term.  Each
   layout is parsed by the compiler's grammar and checked, and its
   findings must be exactly the specification's; the pairings must agree
   with the table.  A few diagnostics are compared whole, with their
   spans. *)

open Bit_layout_check

type record = {
  id : string;
  form : form;
  scope : (string * scope_name) list;
  source : string;
  expected : string list;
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
  { id = ""; form = Pattern { subject = None }; scope = []; source = "";
    expected = [] }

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
  | [ "form"; "builder"; whole ] ->
      { current with form = Builder { whole_bytes = whole = "whole" } }
  | [ "subject"; subject ] ->
      let subject = if subject = "bits" then Subject_bits else Subject_bytes in
      { current with form = Pattern { subject = Some subject } }
  | [ "variable"; name; ty ] ->
      { current with scope = in_scope name ty None :: current.scope }
  | [ "constant"; name; ty; value ] ->
      let constant =
        if integer_type ty = None then None else Some (int_of_string value)
      in
      { current with scope = current.scope @ [ in_scope name ty constant ] }
  | "source" :: _ -> { current with source = rest_after "source " }
  | "finding" :: _ ->
      { current with expected = rest_after "finding " :: current.expected }
  | _ -> Alcotest.failf "%s: unreadable line %S" data line

(* The records of the data, and its pairings. *)
let read path =
  let lines = In_channel.with_open_text path In_channel.input_lines in
  let step (records, pairs, current) line =
    match String.split_on_char ' ' line with
    | [ "end" ] -> (current :: records, pairs, empty)
    | [ "pair"; form; kind; term; verdict ] ->
        (records, (form, kind, term, verdict) :: pairs, current)
    | _ -> (records, pairs, read_record_line current line)
  in
  let records, pairs, _ = List.fold_left step ([], [], empty) lines in
  (List.rev records, List.rev pairs)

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
            ( Val _ | Fun _ | Type _ | Datatype _ | Local _ | Structure _
            | Open _ | Signature _ );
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
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ | Region _ | At _ ->
      Alcotest.failf "%s: not read as a builder" source

(* The findings on a layout, read through the grammar of its form: a bit
   pattern as the pattern of a [val], a builder as its value. *)
let findings record =
  let lookup name = List.assoc_opt name record.scope in
  let source = record.source in
  match record.form with
  | Pattern _ ->
      let { Ast.pattern; _ } =
        only_binding source ("val " ^ source ^ " = ()")
      in
      check record.form ~lookup ~span:pattern.span (bit_pattern source pattern)
  | Builder _ ->
      let { Ast.definition; _ } = only_binding source ("val _ = " ^ source) in
      check record.form ~lookup ~span:definition.span
        (builder source definition)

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

(* Diagnostics, whole, with where they point. *)
let diagnostic form scope source =
  let record = { id = "golden"; form; scope; source; expected = [] } in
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
          Alcotest.test_case "every pairing" `Quick pairs ] );
      ("diagnostics", [ Alcotest.test_case "goldens" `Quick goldens ]) ]
