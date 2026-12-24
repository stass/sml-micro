(* Tests of Layout: the layout
   vectors of spec/layout that leaf types can state, each named by its
   case file, with the exemption the case gives each declaration; the
   words of every scalar leaf; and declarations in any order.

   Leaves have no reference type, view or array, so a case's reference
   ([ref], [bytes]'s reference word) is stood for by [obj], a datatype of
   one constructor with four scalar words, which is boxed and has no
   nullary constructor: one non-nullable reference, as a [ref] is; a
   [bytes] is [obj] and two scalars.  spec/layout's reference_cycle,
   where an array breaks the cycle, and the malformed cases are not
   stated (no program makes them).

   A representation prints as its kind and, where it has one, the number
   of its null constructor; words print in spec/layout's letters: [s]
   scalar, [r] reference, [n] nullable reference. *)

let at =
  { Span.file = Source_text.path "test.sml";
    start = { line = 1; column = 1 };
    stop = { line = 1; column = 2 } }

let supply = Core_type.supply ()

let instance name = Core_type.datatype supply name at ~enumeration:false

let declare ?(exemption = Core_ir.Not_exempt) declared constructors :
    Core_ir.datatype_declaration =
  {
    declared;
    exemption;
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

let f32 : Core_type.leaf = Float F32

let real : Core_type.leaf = Float F64

let leaf datatype : Core_type.leaf = Datatype datatype

(* An instance of [option], whose declaration is exempt. *)
let option_of name payload =
  let datatype = instance name in
  ( datatype,
    declare ~exemption:Exempt datatype [ ("NONE", []); ("SOME", payload) ] )

(* The stand-in for a reference: boxed (four words), no nullary
   constructor. *)
let obj = instance "obj"

let obj_declaration = declare obj [ ("Obj", [ u32; u32; u32; u32 ]) ]

let bytes = [ leaf obj; u32; u32 ]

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
  | Nullable { null } -> Printf.sprintf "nullable, null %d" null
  | Flat { tagged = true; payload } -> "flat tag " ^ letters payload
  | Flat { tagged = false; payload } -> "flat " ^ letters payload
  | Boxed { null = Some null; _ } -> Printf.sprintf "boxed, null %d" null
  | Boxed { null = None; _ } -> "boxed"

(* [vector declarations expected]: each instance of [expected] has the
   representation and the words stated, and null_constructor agrees with
   the representation. *)
let vector declarations expected =
  let t = Result.get_ok (Layout.program (obj_declaration :: declarations)) in
  List.iter
    (fun (datatype, representation, words) ->
      let name = Core_type.datatype_text datatype in
      let actual = Layout.representation t datatype in
      Alcotest.(check string)
        (name ^ " representation") representation (shown actual);
      Alcotest.(check string)
        (name ^ " words") words
        (letters (Layout.words t (leaf datatype)));
      let null =
        match actual with
        | Nullable { null } -> Some null
        | Boxed { null; _ } -> null
        | Enumeration | Flat _ -> None
      in
      Alcotest.(check (option int))
        (name ^ " null constructor") null
        (Layout.null_constructor t datatype))
    expected

let scalars () =
  let t = Result.get_ok (Layout.program []) in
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
      (Float F32, "s");
      (Float F64, "ss");
      (Bool, "s");
      (Char, "s");
    ];
  Alcotest.(check int) "count" 5 (Layout.count t [ u64; Bool; u64 ])

let options () =
  (* u32_option, nested_option, single_nullary, bytes_option *)
  let u32_option, u32_option_declaration = option_of "u32_option" [ u32 ] in
  let nested, nested_declaration = option_of "nested" [ leaf u32_option ] in
  let token = instance "token" in
  let token_option, token_option_declaration =
    option_of "token_option" [ leaf token ]
  in
  let bytes_option, bytes_option_declaration =
    option_of "bytes_option" bytes
  in
  vector
    [
      u32_option_declaration;
      nested_declaration;
      declare token [ ("Token", []) ];
      token_option_declaration;
      bytes_option_declaration;
    ]
    [
      (u32_option, "flat tag s", "ss");
      (nested, "flat tag ss", "sss");
      (token, "flat ", "");
      (token_option, "enumeration", "s");
      (bytes_option, "flat tag nss", "snss");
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
      declare ~exemption:Exempt result [ ("Ok", []); ("Err", [ leaf send_error ]) ];
    ]
    [
      (level, "enumeration", "s");
      (send_error, "enumeration", "s");
      (result, "flat tag s", "ss");
    ]

let flat () =
  (* left_right, data_retry, summary_record (fields in sorted label
     order), u64_payload, nested_tag, option_flat, span_point *)
  let left_right = instance "left_right" in
  let packet = instance "packet" in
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
  let packet_option, packet_option_declaration =
    option_of "packet_option" [ leaf packet ]
  in
  let extent = instance "extent" in
  vector
    [
      declare left_right [ ("Left", [ u32 ]); ("Right", [ u32; u32 ]) ];
      declare packet [ ("Data", bytes); ("Retry", bytes) ];
      declare summary [ ("Summary", [ u8; u32; i16 ]) ];
      declare at_time [ ("Never", []); ("At", [ u64 ]) ];
      declare span [ ("Span", [ u64; u64 ]) ];
      u32_option_declaration;
      declare reading [ ("Idle", []); ("Reading", [ u8; leaf u32_option ]) ];
      declare both [ ("Both", [ leaf u32_option; leaf u32_option ]) ];
      declare either [ ("Left", [ u32 ]); ("Right", [ u32; u32 ]) ];
      either_option_declaration;
      packet_option_declaration;
      declare extent [ ("Span", [ u64; u64 ]); ("Point", [ u32 ]) ];
    ]
    [
      (left_right, "flat tag ss", "sss");
      (packet, "flat tag nss", "snss");
      (summary, "flat sss", "sss");
      (at_time, "flat tag ss", "sss");
      (span, "boxed", "r");
      (reading, "flat tag sss", "ssss");
      (both, "boxed", "r");
      (either_option, "flat tag sss", "ssss");
      (packet_option, "boxed, null 0", "n");
      (extent, "boxed", "r");
    ]

let floats () =
  (* real_option, float_payload: an f32 is one scalar word and a real two,
     as a u64 is; the record {gain : f32, offset : real} is its fields in
     sorted label order *)
  let real_option, real_option_declaration =
    option_of "real_option" [ real ]
  in
  let f32_option, f32_option_declaration = option_of "f32_option" [ f32 ] in
  let setting = instance "setting" in
  let fix = instance "fix" in
  let mark = instance "mark" in
  vector
    [
      real_option_declaration;
      f32_option_declaration;
      declare setting [ ("Muted", []); ("Level", [ f32; real ]) ];
      declare fix [ ("Fix", [ real; real ]); ("Lost", [ f32 ]) ];
      declare mark [ ("Mark", [ u32; real ] @ bytes); ("Unmarked", []) ];
    ]
    [
      (real_option, "flat tag ss", "sss");
      (f32_option, "flat tag s", "ss");
      (setting, "flat tag sss", "ssss");
      (fix, "boxed", "r");
      (mark, "boxed, null 1", "n");
    ]

let boxed_with_null () =
  (* empty_pair, value_error, lexeme: the first nullary constructor is
     null, a further one an image singleton *)
  let entry = instance "entry" in
  let outcome = instance "outcome" in
  let lexeme = instance "lexeme" in
  vector
    [
      declare entry [ ("Empty", []); ("Pair", bytes @ [ u32 ]) ];
      declare outcome [ ("Value", bytes); ("Error", [ u32 ]) ];
      declare lexeme [ ("Eof", []); ("Comma", []); ("Word", bytes @ [ u32 ]) ];
    ]
    [
      (entry, "boxed, null 0", "n");
      (outcome, "boxed", "r");
      (lexeme, "boxed, null 0", "n");
    ]

let recursive () =
  (* u32_list, tree, end_next, mutual_recursion, recursive_option,
     option_of_self *)
  let list = instance "u32_list" in
  let list_option, list_option_declaration =
    option_of "u32_list_option" [ leaf list ]
  in
  let tree = instance "tree" in
  let c = instance "c" in
  let a = instance "a" in
  let b = instance "b" in
  let node = instance "node" in
  let node_option, node_option_declaration =
    option_of "node_option" [ leaf node ]
  in
  let s = instance "s" in
  let s_option, s_option_declaration = option_of "s_option" [ leaf s ] in
  vector
    [
      declare list [ ("nil", []); ("::", [ u32; leaf list ]) ];
      list_option_declaration;
      declare tree [ ("Leaf", []); ("Node", [ leaf tree; u32; leaf tree ]) ];
      declare c [ ("End", []); ("Next", [ leaf c ]) ];
      declare a [ ("Stop", []); ("Go", [ u32; leaf b ]) ];
      declare b [ ("Back", [ leaf a ]) ];
      node_option_declaration;
      declare node [ ("Node", [ u32; leaf node_option ]) ];
      declare s [ ("A", []); ("B", [ u32; leaf s_option ]) ];
      s_option_declaration;
    ]
    [
      (list, "boxed, null 0", "n");
      (list_option, "flat tag n", "sn");
      (tree, "boxed, null 0", "n");
      (c, "boxed, null 0", "n");
      (a, "boxed, null 0", "n");
      (b, "boxed", "r");
      (node, "boxed", "r");
      (node_option, "nullable, null 0", "n");
      (s, "boxed, null 0", "n");
      (s_option, "flat tag n", "sn");
    ]

let presence () =
  (* presence (with recursive_option's node): the exemption follows the
     declaration's structure, not its name.  [Absent | Present of node]
     declared after node is on no cycle and is what [node option] is; as
     ['a maybe] around mnode it is exempt; declared together with tnode
     it names tnode, is not exempt and is boxed. *)
  let node = instance "node" in
  let node_option, node_option_declaration =
    option_of "node_option" [ leaf node ]
  in
  let presence = instance "presence" in
  let mnode = instance "mnode" in
  let mnode_maybe = instance "mnode_maybe" in
  let tnode = instance "tnode" in
  let tpresence = instance "tpresence" in
  vector
    [
      node_option_declaration;
      declare node [ ("Node", [ u32; leaf node_option ]) ];
      declare presence [ ("Absent", []); ("Present", [ leaf node ]) ];
      declare ~exemption:Exempt mnode_maybe
        [ ("MAbsent", []); ("MPresent", [ leaf mnode ]) ];
      declare mnode [ ("MNode", [ u32; leaf mnode_maybe ]) ];
      declare tnode [ ("TNode", [ u32; leaf tpresence ]) ];
      declare tpresence [ ("TAbsent", []); ("TPresent", [ leaf tnode ]) ];
    ]
    [
      (presence, "nullable, null 0", "n");
      (mnode_maybe, "nullable, null 0", "n");
      (mnode, "boxed", "r");
      (tnode, "boxed", "r");
      (tpresence, "boxed, null 0", "n");
    ]

let wrappers () =
  (* tagged_wrapper: ['a tagged = Tagged of 'a option * u32] names option,
     so it is not exempt and is boxed on item's cycle.  wrapped_pair:
     ['a w = W of 'a * u32 * u32] is exempt, so [t w] is flat, and the
     option of [t w * u32] is four words wide, so boxed. *)
  let item = instance "item" in
  let item_tagged = instance "item_tagged" in
  let item_option, item_option_declaration =
    option_of "item_option" [ leaf item ]
  in
  let t = instance "t" in
  let t_w = instance "t_w" in
  let tw_option, tw_option_declaration =
    option_of "tw_option" [ leaf t_w; u32 ]
  in
  vector
    [
      declare item [ ("Item", [ u32; leaf item_tagged ]) ];
      declare item_tagged [ ("Tagged", [ leaf item_option; u32 ]) ];
      item_option_declaration;
      declare t [ ("T", [ leaf tw_option ]) ];
      declare ~exemption:Exempt t_w [ ("W", [ leaf t; u32; u32 ]) ];
      tw_option_declaration;
    ]
    [
      (item, "boxed", "r");
      (item_tagged, "boxed", "r");
      (item_option, "nullable, null 0", "n");
      (t, "boxed", "r");
      (t_w, "flat rss", "rss");
      (tw_option, "boxed, null 0", "n");
    ]

(* Where a constructor's values lie: a boxed datatype's constructor other
   than its null one is an image singleton exactly when its payload has
   no word, whether it has no leaf ([unit]) or leaves of no word, and is
   built otherwise; its null and any other datatype's constructors lie in
   slots.  It fails when singleton-ness is decided by the source payload
   rather than by its words. *)
let placements () =
  let z = instance "z" in
  let tree = instance "tree" in
  let t =
    match
      Layout.program
        [
          declare z [ ("Z", []) ];
          declare tree
            [
              ("Leaf", []);
              ("Unit", []);
              ("Wordless", [ leaf z ]);
              ("Node", [ leaf tree; u32; leaf tree ]);
            ];
        ]
    with
    | Ok t -> t
    | Error _ -> Alcotest.fail "refused"
  in
  let placement datatype number =
    match Layout.placement t datatype number with
    | In_slots -> "slots"
    | Object_built -> "built"
    | Image_singleton -> "singleton"
  in
  Alcotest.(check (list string))
    "placements"
    [ "slots"; "slots"; "singleton"; "singleton"; "built" ]
    (placement z 0 :: List.init 4 (placement tree))

let zero_slot_payload () =
  (* zero_slot_payload: a payload of [z = Z] has no word, so its
     constructor is nullary and null, in either order *)
  let z = instance "z" in
  let held = instance "held" in
  let held_r = instance "held_r" in
  (* Not in spec/layout (tracker nullable_one_nullary_datatypes): on a
     cycle, whether a payload has a word is decided by occupancy, through
     [zz = ZZ of z * z], which has one constructor and no word, in either
     order of the constructors. *)
  let zz = instance "zz" in
  let chain = instance "chain" in
  let chain_r = instance "chain_r" in
  vector
    [
      declare z [ ("Z", []) ];
      declare held [ ("Empty", [ leaf z ]); ("Present", [ leaf obj ]) ];
      declare held_r [ ("PresentR", [ leaf obj ]); ("EmptyR", [ leaf z ]) ];
      declare zz [ ("ZZ", [ leaf z; leaf z ]) ];
      declare chain [ ("End", [ leaf zz ]); ("Link", [ u32; leaf chain ]) ];
      declare chain_r [ ("LinkR", [ u32; leaf chain_r ]); ("EndR", [ leaf zz ]) ];
    ]
    [
      (z, "flat ", "");
      (held, "nullable, null 0", "n");
      (held_r, "nullable, null 1", "n");
      (zz, "flat ", "");
      (chain, "boxed, null 0", "n");
      (chain_r, "boxed, null 1", "n");
    ]

let option_in_cycle () =
  (* option_in_cycle: [queue = Queue of u32 * (queue * u32) option] and
     [chunk = Chunk of (chunk * bytes) option] *)
  let queue = instance "queue" in
  let queue_option, queue_option_declaration =
    option_of "queue_pair_option" [ leaf queue; u32 ]
  in
  let chunk = instance "chunk" in
  let chunk_option, chunk_option_declaration =
    option_of "chunk_pair_option" (leaf chunk :: bytes)
  in
  vector
    [
      declare queue [ ("Queue", [ u32; leaf queue_option ]) ];
      queue_option_declaration;
      declare chunk [ ("Chunk", [ leaf chunk_option ]) ];
      chunk_option_declaration;
    ]
    [
      (queue, "boxed", "r");
      (queue_option, "flat tag ns", "sns");
      (chunk, "boxed", "r");
      (chunk_option, "boxed, null 0", "n");
    ]

let references () =
  (* reference_wrappers and option_boxed *)
  let ref_option, ref_option_declaration =
    option_of "ref_option" [ leaf obj ]
  in
  let handle = instance "handle" in
  let handle_option, handle_option_declaration =
    option_of "handle_option" [ leaf handle ]
  in
  let link = instance "link" in
  let cursor = instance "cursor" in
  let shelf = instance "shelf" in
  let shelf_option, shelf_option_declaration =
    option_of "shelf_option" [ leaf shelf ]
  in
  let outcome = instance "outcome" in
  let outcome_option, outcome_option_declaration =
    option_of "outcome_option" [ leaf outcome ]
  in
  let outcome_option_option, outcome_option_option_declaration =
    option_of "outcome_option_option" [ leaf outcome_option ]
  in
  vector
    [
      ref_option_declaration;
      declare handle [ ("Handle", [ leaf obj ]) ];
      handle_option_declaration;
      declare link [ ("Nil", []); ("Box", [ leaf obj ]) ];
      declare cursor
        [
          ("Start", []);
          ("At", [ leaf obj; u32 ]);
          ("Shared", [ leaf obj ]);
        ];
      declare shelf [ ("Shelf", [ leaf ref_option ]) ];
      shelf_option_declaration;
      declare outcome [ ("Value", bytes); ("Error", [ u32 ]) ];
      outcome_option_declaration;
      outcome_option_option_declaration;
    ]
    [
      (ref_option, "nullable, null 0", "n");
      (handle, "flat r", "r");
      (handle_option, "nullable, null 0", "n");
      (link, "nullable, null 0", "n");
      (cursor, "flat tag ns", "sns");
      (shelf, "flat n", "n");
      (shelf_option, "flat tag n", "sn");
      (outcome_option, "nullable, null 0", "n");
      (outcome_option_option, "flat tag n", "sn");
    ]

(* The datatypes that reach themselves through a ref, on both sides of the
   rule: the cases linked, linked_exempt and unlinked. *)
let linked () =
  (* linked: node, the disk around an option of itself and page reach
     themselves through a ref with two payload words, and entry with one. *)
  let node = instance "node" in
  let disk = instance "disk" in
  let disk_option, disk_option_declaration =
    option_of "disk option" [ leaf disk ]
  in
  let page = instance "page" in
  let entry = instance "entry" in
  (* One step of the cycle of link and hop passes through no ref; stage has
     two nullary constructors. *)
  let link = instance "link" in
  let hop = instance "hop" in
  let stage = instance "stage" in
  vector
    [
      declare node [ ("End", []); ("Node", [ u32; Ref [ leaf node ] ]) ];
      declare disk [ ("Disk", [ u32; Ref [ leaf disk_option ] ]) ];
      disk_option_declaration;
      declare page [ ("Page", [ u32; Ref [ leaf entry ] ]) ];
      declare entry [ ("Entry", [ Ref [ leaf page ] ]) ];
      declare link [ ("Link", [ leaf hop; u32 ]) ];
      declare hop [ ("Hop", [ u32; Ref [ leaf link ] ]) ];
      declare stage
        [ ("Idle", []); ("Done", []); ("Stage", [ u32; Ref [ leaf stage ] ]) ];
    ]
    [
      (node, "boxed, null 0", "n");
      (disk, "boxed", "r");
      (disk_option, "nullable, null 0", "n");
      (page, "boxed", "r");
      (entry, "flat r", "r");
      (link, "boxed", "r");
      (hop, "boxed", "r");
      (stage, "boxed, null 0", "n");
    ];
  (* linked_exempt: an option of a pair around item reaches itself through
     item's ref and is exempt there too; 'a cell is exempt outside refs
     alone. *)
  let item = instance "item" in
  let pair_option, pair_option_declaration =
    option_of "(item * u32) option" [ leaf item; u32 ]
  in
  let cell = instance "u32 cell" in
  vector
    [
      declare item [ ("Item", [ u32; Ref [ leaf pair_option ] ]) ];
      pair_option_declaration;
      declare ~exemption:Exempt_outside_refs cell
        [ ("Cell", [ u32; Ref [ leaf cell ] ]) ];
    ]
    [
      (item, "boxed", "r");
      (pair_option, "flat tag ns", "sns");
      (cell, "boxed", "r");
    ];
  (* unlinked: one payload word, a cycle through an array, an array in the
     ref, a ref that leads to a cycle and not back, and an instance not
     exempt in refs whose cycle passes through none. *)
  let chain = instance "chain" in
  let step = instance "step" in
  let grid = instance "grid" in
  let table = instance "table" in
  let gauge = instance "gauge" in
  let int_option, int_option_declaration = option_of "int option" [ u32 ] in
  let tree = instance "tree" in
  let tree_entry = instance "tree entry" in
  vector
    [
      declare chain [ ("Stop", []); ("Next", [ Ref [ leaf chain ] ]) ];
      declare step
        [ ("Halt", []); ("Skip", []); ("Jump", [ Ref [ leaf step ] ]) ];
      declare grid [ ("Blank", []); ("Grid", [ u32; Array [ leaf grid ] ]) ];
      declare table [ ("Table", [ u32; Ref [ Array [ leaf table ] ] ]) ];
      declare gauge [ ("Off", []); ("Gauge", [ u32; Ref [ leaf chain ] ]) ];
      int_option_declaration;
      declare tree [ ("Leaf", []); ("Tree", [ leaf tree_entry ]) ];
      declare ~exemption:Exempt_outside_refs tree_entry
        [ ("Entry", [ leaf tree; Ref [ leaf int_option ] ]) ];
    ]
    [
      (chain, "nullable, null 0", "n");
      (step, "flat tag n", "sn");
      (grid, "flat tag sn", "ssn");
      (table, "flat sr", "sr");
      (gauge, "flat tag sn", "ssn");
      (tree, "boxed, null 0", "n");
      (tree_entry, "flat nr", "nr");
    ]

(* Layout does not depend on the order of the declarations: an instance
   may come before its payload, and a cycle may be entered at an exempt
   instance (Mono enters it where its walk first meets it).  [t = T of t
   option option] is boxed; [t option] is a nullable reference and [t
   option option] a tag and that reference; [s = A | B of u32 * s option]
   is boxed with A null, in either order. *)
let order () =
  let u32_option, u32_option_declaration = option_of "u32_option" [ u32 ] in
  let wrapper = instance "wrapper" in
  let t = instance "t" in
  let t_option, t_option_declaration = option_of "t_option" [ leaf t ] in
  let t_option_option, t_option_option_declaration =
    option_of "t_option_option" [ leaf t_option ]
  in
  let t_declaration = declare t [ ("T", [ leaf t_option_option ]) ] in
  let s = instance "s" in
  let s_option, s_option_declaration = option_of "s_option" [ leaf s ] in
  let expected =
    [
      (wrapper, "flat ss", "ss");
      (t, "boxed", "r");
      (t_option, "nullable, null 0", "n");
      (t_option_option, "flat tag n", "sn");
      (s, "boxed, null 0", "n");
      (s_option, "flat tag n", "sn");
    ]
  in
  let declarations =
    [
      declare wrapper [ ("W", [ leaf u32_option ]) ];
      u32_option_declaration;
      t_option_option_declaration;
      t_option_declaration;
      t_declaration;
      s_option_declaration;
      declare s [ ("A", []); ("B", [ u32; leaf s_option ]) ];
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
          Alcotest.test_case "floats" `Quick floats;
          Alcotest.test_case "boxed with null" `Quick boxed_with_null;
          Alcotest.test_case "placements" `Quick placements;
          Alcotest.test_case "recursive" `Quick recursive;
          Alcotest.test_case "presence" `Quick presence;
          Alcotest.test_case "wrappers" `Quick wrappers;
          Alcotest.test_case "zero-slot payload" `Quick zero_slot_payload;
          Alcotest.test_case "option in a cycle" `Quick option_in_cycle;
          Alcotest.test_case "references" `Quick references;
          Alcotest.test_case "linked" `Quick linked;
        ] );
      ("order", [ Alcotest.test_case "any order" `Quick order ]);
    ]
