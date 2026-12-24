(* Fuzz targets of Kind.read, the reader of a declaration of kinds of device.

   One takes texts that are near a declaration: a printed one with pieces of
   TOML's and the format's words put into it, over it, or in place of it.  The
   reader answers each without raising, a refusal in one line of printable
   ASCII, and what it reads of one is within the bounds of the instruction
   set.  The other prints a random structure in a random order of its tables,
   keys and names, with comments, and expects the structure back, its
   identification that of any other order.  The random states have fixed
   seeds. *)

module Gen = QCheck2.Gen

(* {1 A random structure, and its text in a random order} *)

let scalar_names = [ "bool"; "i8"; "i16"; "i32"; "i64"; "u8"; "u16"; "u32"; "u64" ]

let scalars : (string * Kind.scalar) list =
  List.combine scalar_names
    [ Kind.Bool; Integer I8; Integer I16; Integer I32; Integer I64; Integer U8; Integer U16; Integer U32;
      Integer U64 ]

let form_names : (Kind.form * string) list = [ (Call, "call"); (Take, "take"); (Take_prefix, "take_prefix"); (Fill, "fill") ]

let scalars_gen most = Gen.list_size (Gen.int_range 0 most) (Gen.oneof_list (List.map snd scalars))

(* At least [least] of [names], in their order. *)
let some_of ~least names =
  Gen.(
    int_range least (List.length names) >>= fun count ->
    map
      (fun shuffled -> List.sort compare (List.filteri (fun i _ -> i < count) shuffled))
      (shuffle_list names))

let all gens = Gen.flatten_list gens

let operation_gen operation : Kind.operation Gen.t =
  Gen.(
    oneof_list (List.map fst form_names) >>= fun form ->
    some_of ~least:(if form = Kind.Call then 0 else 1) [ "Busy"; "Empty"; "Lost"; "a_1" ] >>= fun cases ->
    all (List.map (fun case -> map (fun carries -> { Kind.case; carries }) (scalars_gen 1)) cases)
    >>= fun errors ->
    scalars_gen 3 >>= fun arguments ->
    (if form = Kind.Call then scalars_gen 2 else pure []) >>= fun results ->
    int_range 0 13 >|= fun price -> { Kind.operation; form; arguments; results; errors; price })

let fits operation = Kind.argument_words operation <= 3 && Kind.answer_words operation <= 2

let limits integer =
  let { Types.bits; signed } = Types.integer_form integer in
  let least = if signed then -(1 lsl (bits - 1)) else 0 in
  (least, least + (1 lsl bits) - 1)

let integers_gen integer =
  let least, greatest = limits integer in
  Gen.(
    int_range least greatest >>= fun least ->
    map (fun greatest -> Kind.Integers { integer; least; greatest }) (int_range least greatest))

let default_gen (values : Kind.values) =
  Gen.option
    (match values with
     | Flag -> Gen.int_range 0 1
     | Integers { least; greatest; _ } -> Gen.int_range least greatest
     | Words words -> Gen.int_range 0 (List.length words - 1))

let parameter_gen parameter : Kind.parameter Gen.t =
  Gen.(
    oneof
      [ pure Kind.Flag; map (fun words -> Kind.Words words) (some_of ~least:1 [ "Up"; "down"; "int" ]);
        oneof_list [ Types.I8; I16; I32; U8; U16; U32 ] >>= integers_gen ]
    >>= fun values ->
    map (fun default -> { Kind.parameter; values; default }) (default_gen values))

let kind_gen name operations : Kind.t Gen.t =
  Gen.(
    all (List.map operation_gen operations) >>= fun operations ->
    some_of ~least:1 [ "drain"; "drop"; "off" ] >>= fun ends ->
    oneof_list ends >>= fun default_end ->
    some_of ~least:0 [ "line"; "pace"; "pin" ] >>= fun names ->
    all (List.map parameter_gen names) >>= fun parameters ->
    (if names = [] then pure [] else some_of ~least:0 names) >|= fun identity ->
    { Kind.name = "Fuzz." ^ name; identification = ""; operations; ends; default_end; parameters;
      identity })

let structure_gen : Kind.structure Gen.t =
  Gen.(
    pair (some_of ~least:1 [ "clear"; "set"; "toggle" ]) (some_of ~least:0 [ "read"; "send" ])
    >>= fun (first, second) ->
    all (kind_gen "line" first :: (if second = [] then [] else [ kind_gen "wire" second ]))
    >|= fun kinds -> { Kind.structure = "Fuzz"; kinds })

let quoted name = "\"" ^ name ^ "\""
let array names = "[" ^ String.concat ", " names ^ "]"

let quoted_type scalar =
  quoted (fst (List.find (fun (_, other) -> other = scalar) scalars))

let types listed = array (List.map quoted_type listed)

let shuffled join pieces = Gen.map (String.concat join) (Gen.shuffle_list pieces)
let inline members = Gen.map (fun text -> "{ " ^ text ^ " }") (shuffled ", " members)
let quoted_array names = Gen.map (fun names -> array (List.map quoted names)) (Gen.shuffle_list names)

(* The whole operation on one line, or as a table of its own. *)
let operation_text kind { Kind.operation; form; arguments; results; errors; price } =
  let error { Kind.case; carries } = case ^ " = " ^ types carries in
  Gen.(
    inline (List.map error errors) >>= fun errors_text ->
    let members =
      [ "form = " ^ quoted (List.assoc form form_names); Printf.sprintf "price = %d" price ]
      @ (if arguments = [] then [] else [ "arguments = " ^ types arguments ])
      @ (if results = [] then [] else [ "results = " ^ types results ])
      @ if errors = [] then [] else [ "errors = " ^ errors_text ]
    in
    let header = Printf.sprintf "[kind.%s.operations.%s] # an operation\n" kind operation in
    map (fun text -> header ^ text ^ "\n") (shuffled "\n" members))

(* The range is left out where it is the whole of the type. *)
let parameter_text { Kind.parameter; values; default } =
  let key name value = name ^ " = " ^ value in
  let stated, spelled =
    match values with
    | Flag -> (Gen.pure [ key "type" (quoted "bool") ], fun number -> string_of_bool (number = 1))
    | Integers { integer; least; greatest } ->
      let first, last = limits integer in
      let unless whole name number = if number = whole then [] else [ key name (string_of_int number) ] in
      ( Gen.pure
          ((key "type" (quoted_type (Integer integer)) :: unless first "least" least)
           @ unless last "greatest" greatest),
        string_of_int )
    | Words words ->
      ( Gen.map (fun words -> [ key "words" words ]) (quoted_array words),
        fun number -> quoted (List.nth words number) )
  in
  let default = List.map (fun number -> key "default" (spelled number)) (Option.to_list default) in
  Gen.(stated >>= fun stated -> map (key parameter) (inline (stated @ default)))

let kind_text { Kind.name; operations; ends; default_end; parameters; identity; _ } =
  let kind = String.sub name 5 (String.length name - 5) in
  Gen.(
    quoted_array ends >>= fun ends ->
    quoted_array identity >>= fun identity ->
    all (List.map parameter_text parameters) >>= fun parameters ->
    inline parameters >>= fun parameters ->
    shuffled "\n"
      [ "ends = " ^ ends; "default_end = " ^ quoted default_end; "identity = " ^ identity;
        "parameters = " ^ parameters; "# a kind" ]
    >>= fun keys ->
    all (List.map (operation_text kind) operations) >|= fun operations ->
    Printf.sprintf "[kind.%s]\n%s\n" kind keys :: operations)

let structure_text ({ kinds; _ } : Kind.structure) =
  Gen.(
    all (List.map kind_text kinds) >>= fun tables ->
    map (fun tables -> "structure = \"Fuzz\"\n" ^ tables) (shuffled "" (List.concat tables)))

let declared_gen =
  Gen.(structure_gen >>= fun structure ->
       map2 (fun a b -> (structure, a, b)) (structure_text structure) (structure_text structure))

let unidentified (structure : Kind.structure) =
  { structure with
    kinds = List.map (fun (kind : Kind.t) -> { kind with identification = "" }) structure.kinds }

let read_back (structure, text, reordered) =
  let within = List.for_all (fun (kind : Kind.t) -> List.for_all fits kind.operations) structure.Kind.kinds in
  match (Kind.read text, Kind.read reordered) with
  | Ok read, Ok again -> within && unidentified read = structure && read = again
  | Error _, Error _ -> not within
  | Ok _, Error _ | Error _, Ok _ -> false

(* {1 Any text} *)

let words =
  [ "["; "]"; "[["; "]]"; "{"; "}"; "="; "."; ","; "\n"; "\""; "\"\"\""; "'"; "'''"; "\\"; "#"; "kind";
    "structure"; "operations"; "form"; "\"call\""; "\"take\""; "price"; "errors"; "arguments"; "\"u64\"";
    "ends"; "default_end"; "parameters"; "least"; "words"; "default"; "identity"; "set"; "line"; "a"; "0x"; "1"; "-"; "1e9"; "9223372036854775808";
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
  match Kind.read text with
  | Error reason -> is_ascii_line reason
  | Ok { kinds; _ } ->
    kinds <> []
    && List.for_all
         (fun ({ operations; ends; identification; _ } : Kind.t) ->
           operations <> [] && List.length operations <= 256 && ends <> []
           && String.length identification = 8 && List.for_all fits operations)
         kinds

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
          Alcotest.test_case "the texts of most work" `Quick deep_texts ] ) ]
