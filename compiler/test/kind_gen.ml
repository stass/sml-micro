(* Kind_gen: random declarations of kinds of device for the tests: a structure
   within the format's bounds but for the words that a call takes and answers,
   and its text in a random order of its tables, keys and names, with comments.
   Some names are words of C or hold the marks that a composed name has. *)

module Gen = QCheck2.Gen

let scalar_names = [ "bool"; "i8"; "i16"; "i32"; "i64"; "u8"; "u16"; "u32"; "u64" ]

let scalars : (string * Kind.scalar) list =
  List.combine scalar_names
    [ Kind.Bool; Integer I8; Integer I16; Integer I32; Integer I64; Integer U8; Integer U16; Integer U32;
      Integer U64 ]

let form_names : (Kind.form * string) list =
  [ (Call, "call"); (Take, "take"); (Take_prefix, "take_prefix"); (Fill, "fill") ]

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
    some_of
      ~least:(if form = Kind.Call then 0 else 1)
      [ "Busy"; "Empty"; "Lost"; "a_1"; "main"; "void_" ]
    >>= fun cases ->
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
  match values with
  | Flag -> Gen.option (Gen.int_range 0 1)
  | Integers { least; greatest; _ } -> Gen.option (Gen.int_range least greatest)
  | Words words -> Gen.option (Gen.int_range 0 (List.length words - 1))
  | Bytes _ -> Gen.pure None

let bytes_gen =
  Gen.(
    int_range 0 255 >>= fun least ->
    map (fun greatest -> Kind.Bytes { least; greatest }) (int_range least 255))

let parameter_gen parameter : Kind.parameter Gen.t =
  Gen.(
    oneof
      [ pure Kind.Flag; map (fun words -> Kind.Words words) (some_of ~least:1 [ "Up"; "down"; "int"; "a_b" ]);
        oneof_list [ Types.I8; I16; I32; U8; U16; U32 ] >>= integers_gen;
        bytes_gen ]
    >>= fun values ->
    map (fun default -> { Kind.parameter; values; default }) (default_gen values))

let kind_gen name operations : Kind.t Gen.t =
  Gen.(
    all (List.map operation_gen operations) >>= fun operations ->
    some_of ~least:1 [ "drain"; "drop"; "off"; "while"; "set" ] >>= fun ends ->
    oneof_list ends >>= fun default_end ->
    some_of ~least:0 [ "line"; "pace"; "pin"; "register"; "UINT32_MAX"; "a__b" ] >>= fun names ->
    all (List.map parameter_gen names) >>= fun parameters ->
    (if names = [] then pure [] else some_of ~least:0 names) >>= fun identity ->
    map
      (fun setting ->
        { Kind.name = "Fuzz." ^ name; identification = ""; operations; ends; default_end; parameters;
          identity; setting })
      bool)

let structure_gen : Kind.structure Gen.t =
  Gen.(
    pair
      (some_of ~least:1 [ "clear"; "set"; "static"; "smlm_fake_call"; "t_"; "toggle" ])
      (some_of ~least:0 [ "read"; "send" ])
    >>= fun (first, second) ->
    all (kind_gen "line" first :: (if second = [] then [] else [ kind_gen "wire" second ]))
    >|= fun kinds -> { Kind.structure = "Fuzz"; basis = false; kinds })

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
    | Bytes { least; greatest } ->
      ( Gen.pure
          [ key "type" (quoted "bytes"); key "least" (string_of_int least);
            key "greatest" (string_of_int greatest) ],
        string_of_int )
  in
  let default = List.map (fun number -> key "default" (spelled number)) (Option.to_list default) in
  Gen.(stated >>= fun stated -> map (key parameter) (inline (stated @ default)))

let kind_text { Kind.name; operations; ends; default_end; parameters; identity; setting; _ } =
  let kind = String.sub name 5 (String.length name - 5) in
  Gen.(
    quoted_array ends >>= fun ends ->
    quoted_array identity >>= fun identity ->
    all (List.map parameter_text parameters) >>= fun parameters ->
    inline parameters >>= fun parameters ->
    shuffled "\n"
      [ "ends = " ^ ends; "default_end = " ^ quoted default_end; "identity = " ^ identity;
        "parameters = " ^ parameters; "# a kind"; Printf.sprintf "setting = %b" setting ]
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
