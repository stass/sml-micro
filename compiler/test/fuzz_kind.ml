(* Fuzz targets of Kind.read, the reader of a declaration of kinds of device,
   and of Kinds_c.files, the writer of their C.

   One takes texts that are near a declaration: a printed one with pieces of
   TOML's and the format's words put into it, over it, or in place of it.  The
   reader answers each without raising, a refusal in one line of printable
   ASCII, and what it reads of one is within the bounds of the instruction
   set.  The other prints a random structure (Kind_gen) and expects the
   structure back, its identification that of any other order.  Of each that is
   read, the C written is the generator's own words, its own marks and composed
   names, whatever the declaration holds.  The random states have fixed seeds. *)

open Kind_gen
module Gen = QCheck2.Gen

(* {1 The C} *)

(* Every word of the C that no name is composed of. *)
let fixed_words =
  [ "ifndef"; "define"; "endif"; "include"; "h"; "enum"; "typedef"; "const"; "static"; "extern"; "return";
    "void"; "state"; "first"; "second"; "third"; "uint32_t"; "uint64_t"; "INT64_C"; "smlmicro"; "smlm_fake";
    "smlm_fake_call"; "smlm_fake_open"; "smlm_fake_close"; "smlm_fake_discard"; "smlm_scope_t"; "smlm_lent_t"; "lent";
    "smlm_kinds"; "smlm_kinds_fake"; "smlm_kinds_table"; "smlm_kind_t"; "smlm_operation_t";
    "smlm_parameter_t"; "smlm_device_call_t"; "SMLM_KINDS_H"; "SMLM_KINDS_FAKE_H"; "SMLM_KINDS_COUNT";
    "SMLM_FORM_CALL"; "SMLM_FORM_TAKE"; "SMLM_FORM_TAKE_PREFIX"; "SMLM_FORM_FILL"; "operations"; "arguments";
    "results"; "form"; "units"; "operation_count"; "parameters"; "parameter_count"; "end_count"; "least";
    "greatest"; "identity"; "identification"; "sort"; "SMLM_SORT_STRING"; "setting" ]

let is_word_byte = function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false
let is_mark c = String.contains " \t\n#\"'\\./*!{}[]()=,;:->" c

(* Every word of the comments, which hold no name of a declaration. *)
let comment_words =
  String.split_on_char ' '
    "0 64 And The What Where Written a an and answered answers are arguments at bits by bytes call can carries \
     declarations driver each edited either end error errors fake fail fill fills first follows for \
     form from function functions h half i16 i32 i64 i8 bool in is it its kind kinds length low number numbers \
     lends none not of operation operations or order parameter parameters place policies range results s smlm_fake \
     smlmc string success table take take_prefix takes taking that the their those two types u16 u32 u64 u8 value \
     what whose with word words"

let words_of text =
  List.filter (( <> ) "")
    (String.split_on_char ' '
       (String.map (fun c -> if is_word_byte c then c else ' ') text))

(* The C with its comments apart; a guard's name stands in one too. *)
let code_and_comments contents =
  List.partition_map
    (function
      | Str.Text code -> Either.Left code
      | Str.Delim comment -> Either.Right comment)
    (Str.full_split (Str.regexp "/\\*\\([^*]\\|\\*[^/]\\)*\\*/") contents)

(* A composed name: one of the prefixes, and after it parts that begin with a
   letter, each [_] in one doubled. *)
let composed = Str.regexp "\\(SMLM_KINDS_[A-Z]+\\|smlm_kinds_[a-z]+\\|smlm_kind\\)\\(_[A-Za-z]\\([A-Za-z0-9]\\|__\\)*\\)+$"

let is_ours word =
  List.mem word fixed_words
  || String.for_all (function '0' .. '9' -> true | _ -> false) word
  || String.starts_with ~prefix:"0x" word
  || Str.string_match composed word 0

let written_c_is_ours structure =
  let judged allowed word =
    List.mem word allowed || is_ours word
    || QCheck2.Test.fail_reportf "in the C: %S" word
  in
  List.for_all
    (fun { Kinds_c.name; contents } ->
      let code, comments = code_and_comments contents in
      let all allowed = List.for_all (fun text -> List.for_all (judged allowed) (words_of text)) in
      is_ours (Filename.chop_extension name)
      && String.for_all (fun c -> is_word_byte c || is_mark c) contents
      && all [] code && all comment_words comments)
    (List.filter
       (fun { Kinds_c.name; _ } -> Filename.check_suffix name ".c" || Filename.check_suffix name ".h")
       (Kinds_c.files [ structure ]))

let unidentified (structure : Kind.structure) =
  { structure with
    kinds = List.map (fun (kind : Kind.t) -> { kind with identification = "" }) structure.kinds }

let read_back (structure, text, reordered) =
  let within = List.for_all (fun (kind : Kind.t) -> List.for_all fits kind.operations) structure.Kind.kinds in
  match (Kind.read ~path:"k.toml" text, Kind.read ~path:"k.toml" reordered) with
  | Ok read, Ok again ->
    within && unidentified read = structure && read = again && written_c_is_ours read
  | Error _, Error _ -> not within
  | Ok _, Error _ | Error _, Ok _ -> false

(* {1 Any text} *)

let words =
  [ "["; "]"; "[["; "]]"; "{"; "}"; "="; "."; ","; "\n"; "\""; "\"\"\""; "'"; "'''"; "\\"; "#"; "kind";
    "structure"; "operations"; "form"; "\"call\""; "\"take\""; "price"; "errors"; "arguments"; "\"u64\""; "\"bytes\"";
    "ends"; "default_end"; "parameters"; "least"; "words"; "default"; "identity"; "setting"; "basis"; "greatest"; "set"; "line"; "a"; "0x"; "1"; "-"; "1e9"; "9223372036854775808";
    "true"; "inf"; "1979-05-27"; "\\u00"; "\255"; "\000"; " " ]

let text_gen =
  Gen.(
    map (String.concat "") (list_size (int_range 0 12) (oneof_list words)) >>= fun piece ->
    structure_gen >>= structure_text >>= fun text ->
    pair (int_range 0 (String.length text)) (int_range 0 20) >>= fun (at, cut) ->
    let resumed = min (String.length text) (at + cut) in
    let after = String.sub text resumed (String.length text - resumed) in
    oneof_list [ piece; String.sub text 0 at ^ piece ^ after; String.sub text 0 at ^ piece ])

let is_ascii_line text = String.for_all (fun c -> c >= ' ' && c <= '~') text

let answered text =
  match Kind.read ~path:"k.toml" text with
  | Error reason -> is_ascii_line reason
  | Ok ({ kinds; _ } as read) ->
    kinds <> []
    && List.for_all
         (fun ({ operations; ends; identification; _ } : Kind.t) ->
           operations <> [] && List.length operations <= 256 && ends <> []
           && String.length identification = 8 && List.for_all fits operations)
         kinds
    && written_c_is_ours read

(* The texts of the bound's length on which a parser nests or compares the
   most. *)
let deep_texts () =
  let bound = Toml_table.max_bytes in
  let repeated count text = String.concat "" (List.init count (fun _ -> text)) in
  List.iter
    (fun text -> Alcotest.(check bool) "answered" true (answered text))
    [ "a = " ^ String.make (bound - 4) '[';
      "kind" ^ repeated ((bound - 8) / 2) ".a" ^ " = 1";
      String.concat "" (List.init (bound / 9) (Printf.sprintf "a%d = 1\n"));
      "structure = \"A\"\n[kind.a.parameters]\n"
      ^ String.concat "" (List.init ((bound - 40) / 20) (Printf.sprintf "a%d={type=\"u8\"}\n")) ]

(* The C grows with the text alone: the longest names in the most operations that
   one text declares. *)
let longest_c () =
  let name prefix i = Printf.sprintf "%s%s%03d" prefix (String.make 28 '_') i in
  let rec declared count =
    let operation i = Printf.sprintf "%s={form=\"call\",price=1}\n" (name "a" i) in
    let text =
      Printf.sprintf "structure=\"%s\"\n[kind.%s]\nends=[\"a\"]\ndefault_end=\"a\"\n[kind.%s.operations]\n"
        (name "S" 0) (name "k" 0) (name "k" 0)
      ^ String.concat "" (List.init count operation)
    in
    if String.length text > Toml_table.max_bytes then declared (count - 1) else text
  in
  match Kind.read ~path:"k.toml" (declared 256) with
  | Error reason -> Alcotest.fail reason
  | Ok structure ->
    let written = List.fold_left (fun sum { Kinds_c.contents; _ } -> sum + String.length contents) 0 in
    Alcotest.(check bool) "below 64 times the text" true
      (written (Kinds_c.files [ structure ]) < 64 * Toml_table.max_bytes)

let target ~name ~count ~seed ~print gen property =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| seed |])
    (QCheck2.Test.make ~name ~count ~print gen property)

let () =
  Alcotest.run "fuzz kind"
    [ ( "targets",
        [ target ~name:"any text is answered" ~count:20_000 ~seed:131 ~print:String.escaped text_gen answered;
          target ~name:"a declaration is read back from any order" ~count:5_000 ~seed:137
            ~print:(fun (_, a, b) -> a ^ "\n---\n" ^ b)
            declared_gen read_back;
          Alcotest.test_case "the texts of most work" `Quick deep_texts;
          Alcotest.test_case "the most C" `Quick longest_c ] ) ]
