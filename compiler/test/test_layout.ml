(* Tests of Layout (design 6, "Representation of datatypes"): the layout
   vectors of spec/layout that leaf types can state, each named by its
   case file, with a recursive datatype standing for a reference where
   the case uses [ref] (a boxed datatype is one non-nullable reference,
   as a [ref] is); the words of every scalar leaf; and declarations in
   any order.  Words print in
   spec/layout's letters: [s] scalar, [r] reference, [n] nullable
   reference. *)

let at =
  { Span.file = Source_text.path "test.sml";
    start = { line = 1; column = 1 };
    stop = { line = 1; column = 2 } }

let supply = Core_type.supply ()

let instance name = Core_type.datatype supply name at

let declare ?(option = false) declared constructors :
    Core_ir.datatype_declaration =
  {
    declared;
    option;
    constructors =
      List.map
        (fun (constructor_name, payload_types) ->
          { Core_ir.constructor_name; payload_types })
        constructors;
  }

let u8 : Core_type.leaf = Integer U8

let i16 : Core_type.leaf = Integer I16

let u32 : Core_type.leaf = Integer U32

let u64 : Core_type.leaf = Integer U64

let leaf datatype : Core_type.leaf = Datatype datatype

let option_of name payload =
  let datatype = instance name in
  ( datatype,
    declare ~option:true datatype [ ("NONE", []); ("SOME", payload) ] )

let letters words =
  String.concat ""
    (List.map
       (function
         | Layout.Scalar -> "s"
         | Reference -> "r"
         | Nullable_reference -> "n")
       words)

let shown : Layout.representation -> string = function
  | Enumeration -> "enumeration"
  | Nullable -> "nullable"
  | Flat { tagged = true; payload } -> "flat tag " ^ letters payload
  | Flat { tagged = false; payload } -> "flat " ^ letters payload
  | Boxed -> "boxed"

(* [vector declarations expected]: each instance of [expected] has the
   representation and the words stated. *)
let vector declarations expected =
  let t = Layout.program declarations in
  List.iter
    (fun (datatype, representation, words) ->
      let name = Core_type.datatype_text datatype in
      Alcotest.(check string)
        (name ^ " representation") representation
        (shown (Layout.representation t datatype));
      Alcotest.(check string)
        (name ^ " words") words
        (letters (Layout.words t (leaf datatype))))
    expected

(* [list] = [Nil | Cons of u32 * list]: recursive, so boxed (list_cell). *)
let list = instance "list"

let list_declaration =
  declare list [ ("Nil", []); ("Cons", [ u32; leaf list ]) ]

let scalars () =
  let t = Layout.program [] in
  List.iter
    (fun (leaf, words) ->
      Alcotest.(check string)
        (Core_type.text leaf) words
        (letters (Layout.words t leaf)))
    [
      (Integer I8, "s");
      (Integer I16, "s");
      (Integer I32, "s");
      (Integer U8, "s");
      (Integer U16, "s");
      (Integer U32, "s");
      (Integer I64, "ss");
      (Integer U64, "ss");
      (Bool, "s");
      (Char, "s");
    ];
  Alcotest.(check int) "count" 5 (Layout.count t [ u64; Bool; u64 ])

let options () =
  (* u32_option, nested_option *)
  let u32_option, u32_option_declaration = option_of "u32_option" [ u32 ] in
  let nested, nested_declaration = option_of "nested" [ leaf u32_option ] in
  (* single_nullary *)
  let token = instance "token" in
  let token_option, token_option_declaration =
    option_of "token_option" [ leaf token ]
  in
  vector
    [
      u32_option_declaration;
      nested_declaration;
      declare token [ ("Token", []) ];
      token_option_declaration;
    ]
    [
      (u32_option, "flat tag s", "ss");
      (nested, "flat tag ss", "sss");
      (token, "flat ", "");
      (token_option, "enumeration", "s");
    ]

let enumerations () =
  (* enum, result_unit_send_error: [Ok of unit] counts as nullary *)
  let level = instance "level" in
  let send_error = instance "sendError" in
  let result = instance "result" in
  vector
    [
      declare level [ ("Low", []); ("Mid", []); ("High", []) ];
      declare send_error [ ("Full", []); ("Closed", []); ("TooLarge", []) ];
      declare result [ ("Ok", []); ("Err", [ leaf send_error ]) ];
    ]
    [
      (level, "enumeration", "s");
      (send_error, "enumeration", "s");
      (result, "flat tag s", "ss");
    ]

let flat () =
  (* left_right, summary_record (fields in sorted label order), u64_payload,
     nested_tag, option_flat *)
  let left_right = instance "left_right" in
  let summary = instance "summary" in
  let at_time = instance "at_time" in
  let span = instance "span" in
  let u32_option, u32_option_declaration = option_of "u32_option" [ u32 ] in
  let reading = instance "reading" in
  let both = instance "both" in
  let either = instance "either" in
  let either_option, either_option_declaration =
    option_of "either_option" [ leaf either ]
  in
  vector
    [
      declare left_right [ ("Left", [ u32 ]); ("Right", [ u32; u32 ]) ];
      declare summary [ ("Summary", [ u8; u32; i16 ]) ];
      declare at_time [ ("Never", []); ("At", [ u64 ]) ];
      declare span [ ("Span", [ u64; u64 ]) ];
      u32_option_declaration;
      declare reading [ ("Idle", []); ("Reading", [ u8; leaf u32_option ]) ];
      declare both [ ("Both", [ leaf u32_option; leaf u32_option ]) ];
      declare either [ ("Left", [ u32 ]); ("Right", [ u32; u32 ]) ];
      either_option_declaration;
    ]
    [
      (left_right, "flat tag ss", "sss");
      (summary, "flat sss", "sss");
      (at_time, "flat tag ss", "sss");
      (span, "boxed", "r");
      (reading, "flat tag sss", "ssss");
      (both, "boxed", "r");
      (either_option, "flat tag sss", "ssss");
    ]

let recursive () =
  (* list_cell, end_next, mutual_recursion, recursive_option *)
  let c = instance "c" in
  let a = instance "a" in
  let b = instance "b" in
  let node = instance "node" in
  let node_option, node_option_declaration =
    option_of "node_option" [ leaf node ]
  in
  vector
    [
      list_declaration;
      declare c [ ("End", []); ("Next", [ leaf c ]) ];
      declare a [ ("Stop", []); ("Go", [ u32; leaf b ]) ];
      declare b [ ("Back", [ leaf a ]) ];
      node_option_declaration;
      declare node [ ("Node", [ u32; leaf node_option ]) ];
    ]
    [
      (list, "boxed", "r");
      (c, "boxed", "r");
      (a, "boxed", "r");
      (b, "boxed", "r");
      (node, "boxed", "r");
      (node_option, "nullable", "n");
    ]

let option_in_cycle () =
  (* option_in_cycle: [queue = Queue of u32 * (queue * u32) option] *)
  let queue = instance "queue" in
  let queue_option, queue_option_declaration =
    option_of "queue_option" [ leaf queue; u32 ]
  in
  vector
    [
      declare queue [ ("Queue", [ u32; leaf queue_option ]) ];
      queue_option_declaration;
    ]
    [ (queue, "boxed", "r"); (queue_option, "flat tag ns", "sns") ]

let references () =
  (* reference_wrappers and value_error, a boxed [list] for the reference *)
  let list_option, list_option_declaration =
    option_of "list_option" [ leaf list ]
  in
  let handle = instance "handle" in
  let handle_option, handle_option_declaration =
    option_of "handle_option" [ leaf handle ]
  in
  let boxed_or_nil = instance "box" in
  let point = instance "point" in
  let shelf = instance "shelf" in
  let shelf_option, shelf_option_declaration =
    option_of "shelf_option" [ leaf shelf ]
  in
  let value_error = instance "value_error" in
  vector
    [
      list_declaration;
      list_option_declaration;
      declare handle [ ("Handle", [ leaf list ]) ];
      handle_option_declaration;
      declare boxed_or_nil [ ("Nil", []); ("Box", [ leaf list ]) ];
      declare point
        [
          ("Start", []);
          ("At", [ leaf list; u32 ]);
          ("Shared", [ leaf list ]);
        ];
      declare shelf [ ("Shelf", [ leaf list_option ]) ];
      shelf_option_declaration;
      declare value_error [ ("Value", [ leaf list; u32 ]); ("Error", [ u32 ]) ];
    ]
    [
      (list_option, "nullable", "n");
      (handle, "flat r", "r");
      (handle_option, "nullable", "n");
      (boxed_or_nil, "flat tag n", "sn");
      (point, "flat tag ns", "sns");
      (shelf, "flat n", "n");
      (shelf_option, "flat tag n", "sn");
      (value_error, "boxed", "r");
    ]

(* Layout does not depend on the order of the declarations: an instance
   may come before its payload, and a cycle may be entered at an [option]
   (Mono enters it where its walk first meets it).  [t = T of t option
   option] is boxed; [t option] is a nullable reference and [t option
   option] a tag and that reference, in either order. *)
let order () =
  let u32_option, u32_option_declaration = option_of "u32_option" [ u32 ] in
  let wrapper = instance "wrapper" in
  let t = instance "t" in
  let t_option, t_option_declaration = option_of "t_option" [ leaf t ] in
  let t_option_option, t_option_option_declaration =
    option_of "t_option_option" [ leaf t_option ]
  in
  let t_declaration = declare t [ ("T", [ leaf t_option_option ]) ] in
  let expected =
    [
      (wrapper, "flat ss", "ss");
      (t, "boxed", "r");
      (t_option, "nullable", "n");
      (t_option_option, "flat tag n", "sn");
    ]
  in
  let declarations =
    [
      declare wrapper [ ("W", [ leaf u32_option ]) ];
      u32_option_declaration;
      t_option_option_declaration;
      t_option_declaration;
      t_declaration;
    ]
  in
  vector declarations expected;
  vector (List.rev declarations) expected

let () =
  Alcotest.run "layout"
    [
      ( "vectors",
        [
          Alcotest.test_case "scalars" `Quick scalars;
          Alcotest.test_case "options" `Quick options;
          Alcotest.test_case "enumerations" `Quick enumerations;
          Alcotest.test_case "flat" `Quick flat;
          Alcotest.test_case "recursive" `Quick recursive;
          Alcotest.test_case "option in a cycle" `Quick option_in_cycle;
          Alcotest.test_case "references" `Quick references;
        ] );
      ("order", [ Alcotest.test_case "any order" `Quick order ]);
    ]
