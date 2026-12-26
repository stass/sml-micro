(* Tests of Cli, the answer smlmc gives an argument list.

   Files are a list of (path, contents) that a fake [read] serves, so no test
   touches the file system.  A stub names the plan item that provides it and
   fails. build answers with the image to write, the same bytes for the same
   source, and refuses a program with the diagnostic of the stage that refused
   it (parse, type, match check, evaluator, entry, the frame and branch
   limits); the answers to the verifier's refusal and to no verdict are
   pinned. asm answers with the file to write, dis with the text to print, and
   each refuses an unreadable, oversized or malformed input with status 1 and
   a message that quotes nothing from it.  As a property over random argument
   lists, the answer to an unknown command does not depend on its words and
   reads no file.  The property's random state has a fixed seed.  The
   executable's output and exit statuses are pinned by the cram test smlmc.t.
   *)

let command_names = [ "build"; "asm"; "dis"; "plan" ]

(* Reads from [files] as the executable reads the file system, and records
   the limit of the last read. *)
let reader files =
  let last_limit = ref None in
  let read ~path ~limit : Cli.input =
    last_limit := Some limit;
    match List.assoc_opt path files with
    | None -> Unreadable "No such file or directory"
    | Some contents when String.length contents > limit -> Too_large
    | Some contents -> Contents contents
  in
  (read, last_limit)

let run files args = Cli.run ~read:(fst (reader files)) args

let check_outcome ~status ~stdout ~stderr (outcome : Cli.outcome) =
  Alcotest.(check int) "exit status" status outcome.status;
  Alcotest.(check string) "standard output" stdout outcome.stdout;
  Alcotest.(check string) "standard error" stderr outcome.stderr

let check_no_write (outcome : Cli.outcome) =
  match outcome.output with
  | Nothing -> ()
  | File _ | Image _ | Files _ -> Alcotest.fail "a file to write"

let stub_names_its_item () =
  let outcome = run [] [ "plan"; "firmware.toml" ] in
  check_outcome
    ~status:2
    ~stdout:""
    ~stderr:"smlmc plan: not implemented yet: provided by plan item M9d.6\n"
    outcome

(* build *)

(* main calls sum twice, so sum is a function of its own, not blocks of
   main; so are the functions main calls
   twice below. *)
let two_sums =
  "fun sum (n : int) : int = if n = 0 then 0 else n + sum (n - 1)\n\
   fun main () = sum 3 + sum 4\n"

let build_text text = run [ ("p.sml", text) ] [ "build"; "p.sml"; "p.img" ]

let app_table = "[app]\nmax_message_bytes = 200\n"

let process_table =
  "[[process]]\nname = \"sum\"\nentry = \"main\"\nstart = 1\nstack_bytes = 1024\n\
   heap_space_bytes = 4096\nscratch_bytes = 64\non_fault = \"stop\"\n"

let manifest = app_table ^ process_table

let little_endian words =
  let bytes = Bytes.create (4 * List.length words) in
  List.iteri (fun word value -> Bytes.set_int32_le bytes (4 * word) (Int32.of_int value)) words;
  Bytes.to_string bytes

let build_app ?(source = "fun main () = 7\n") manifest =
  run [ ("app.toml", manifest); ("p.sml", source) ] [ "build"; "app.toml"; "p.sml"; "p.img" ]

(* An app's image is the image of its source with what the manifest states:
   the count of classes in the header, and the quota section, little-endian,
   the message limit and then the classes' figures. *)
let states_table ?source ?(limit = 200) manifest ~count table =
  let table = little_endian [ limit ] ^ table in
  let outcome = build_app ?source manifest in
  match outcome.output with
  | Image { sources; image; _ } ->
    Alcotest.(check (list string)) "sources" [ "app.toml"; "p.sml" ] sources;
    Alcotest.(check int) "classes" count (String.get_uint8 image.contents 24);
    let bytes = String.length table in
    Alcotest.(check bool) "the table" true
      (List.exists
         (fun start -> String.equal table (String.sub image.contents start bytes))
         (List.init (((String.length image.contents - bytes) / 4) + 1) (fun word -> 4 * word)))
  | Nothing | File _ | Files _ -> Alcotest.failf "no image to write: %s" outcome.stderr

let row ~entry ~stack ~start ~slots ~memory =
  little_endian [ entry; stack; 4096; 64; start lor (slots lsl 16); memory; 0; 0 ]

let app_states_its_class () =
  states_table manifest ~count:1 (row ~entry:0 ~stack:1024 ~start:1 ~slots:1 ~memory:2)

(* The registrations of a class beside its memory class, and its ring with a
   marker for each. *)
let app_states_its_registrations () =
  states_table
    ~source:"fun main ((), self : int Process.mailbox) = ignore (Process.receive self)\n"
    (manifest ^ "mailbox_bytes = 28\nregistrations = 3\n") ~count:1
    (little_endian [ 0; 1024; 4096; 64; 1 lor (1 lsl 16); 2 lor (3 lsl 16); 1; 28 ])

(* The second and the third of four classes restart, each with figures of its
   own at an end of their range; the bounds of the last, which stops, are in no
   image, and neither is an entry of a class that states none. *)
let app_states_its_restarts () =
  let class_ name on_fault rest =
    Printf.sprintf
      "[[process]]\nname = %S\nentry = \"main\"\nstart = 1\nstack_bytes = 1024\n\
       heap_space_bytes = 4096\nscratch_bytes = 64\non_fault = %S\n%s"
      name on_fault rest
  in
  let row = row ~entry:0 ~stack:1024 ~start:1 ~slots:1 ~memory:2 in
  let build_restarts classes table =
    match (build_app (app_table ^ String.concat "" classes)).output with
    | Image { image; _ } ->
      let text = image.contents in
      let length = String.length table in
      Alcotest.(check bool) "the section" true
        (List.exists
           (fun at -> String.equal table (String.sub text at length))
           (List.init (String.length text - length + 1) Fun.id))
    | Nothing | File _ | Files _ -> Alcotest.fail "no image"
  in
  build_restarts
    [ class_ "a" "stop" "";
      class_ "b" "restart-app" "restart_limit = 16\nrestart_window_ms = 1\n";
      class_ "c" "stop" "on_exit = \"restart\"\nrestart_limit = 1\nrestart_window_ms = 4294967295\n";
      class_ "d" "stop" "restart_limit = 2\nrestart_window_ms = 3\n" ]
    (little_endian [ 200 lor (2 lsl 16) ] ^ row ^ row ^ row ^ row
     ^ little_endian
         [ 1 lor (3 lsl 16) lor (1 lsl 24); 16; 1; 2 lor (1 lsl 16) lor (2 lsl 24); 1; 0xFFFFFFFF ]);
  build_restarts [ class_ "a" "stop" "on_exit = \"stop\"\n" ] (little_endian [ 200 ] ^ row)

(* Each end of the range, and the limit of a program with no project file. *)
let app_states_its_message_limit () =
  let table = row ~entry:0 ~stack:1024 ~start:1 ~slots:1 ~memory:2 in
  List.iter
    (fun limit ->
      let app = Printf.sprintf "[app]\nmax_message_bytes = %d\n" limit in
      states_table (app ^ process_table) ~limit ~count:1 table)
    [ 1; 256 ];
  let holds text part =
    let length = String.length part in
    List.exists
      (fun at -> String.equal part (String.sub text at length))
      (List.init (String.length text - length + 1) Fun.id)
  in
  let listed what built part =
    match Result.bind built Driver.listing with
    | Ok text -> Alcotest.(check bool) what true (holds text part)
    | Error _ -> Alcotest.failf "%s: not built" what
  in
  let source = "fun main () = 7\n" in
  listed "the app's limit"
    (Driver.app Driver.chosen ~kinds:(Kinds.release ()) ~path:"p.sml" source
       ~manifest:(Result.get_ok (Manifest.read ~path:"M" manifest)))
    "message limit 200 bytes\n";
  listed "no project file"
    (Driver.program Driver.chosen ~path:"p.sml" source)
    "message limit 64 bytes\n"

let class_table ?(rest = "") ~name ~entry ~start stack =
  Printf.sprintf
    "[[process]]\nname = %S\nentry = %S\nstart = %d\nstack_bytes = %d\n\
     heap_space_bytes = 4096\nscratch_bytes = 64\non_fault = \"stop\"\n%s"
    name entry start stack rest

(* Classes of entries of their own, of one entry twice, compiled once,
   and of two entries whose code is equal but not merged, being written in two
   places; a started class, the default of
   slots, and a spawned one; both memories. *)
let app_states_its_classes () =
  states_table ~count:5
    ~source:
      "fun main () = 7\nstructure Log = struct fun run () = 8 fun again () = 8 end\n"
    (app_table ^ class_table ~name:"a" ~entry:"main" ~start:2 1024
    ^ class_table ~name:"b" ~entry:"Log.run" ~start:0 512 ~rest:"slots = 3\nmemory = \"fast\"\n"
    ^ class_table ~name:"c" ~entry:"main" ~start:1 256 ~rest:"slots = 1\nmemory = \"normal\"\n"
    ^ class_table ~name:"d" ~entry:"Log.again" ~start:65535 256
    ^ class_table ~name:"e" ~entry:"Log.run" ~start:0 256 ~rest:"slots = 65535\n")
    (row ~entry:0 ~stack:1024 ~start:2 ~slots:2 ~memory:2
    ^ row ~entry:1 ~stack:512 ~start:0 ~slots:3 ~memory:1
    ^ row ~entry:0 ~stack:256 ~start:1 ~slots:1 ~memory:2
    ^ row ~entry:2 ~stack:256 ~start:65535 ~slots:65535 ~memory:2
    ^ row ~entry:1 ~stack:256 ~start:0 ~slots:65535 ~memory:2)

let swapped ~from ~into =
  let at =
    List.find
      (fun at -> String.equal from (String.sub manifest at (String.length from)))
      (List.init (String.length manifest - String.length from + 1) Fun.id)
  in
  String.sub manifest 0 at ^ into
  ^ String.sub manifest (at + String.length from)
      (String.length manifest - at - String.length from)

(* The most registration slots that one word tells apart, 131,072 process slots
   of 32,768, are taken, and one process slot more is refused. *)
let registrations_told_apart () =
  let app last =
    app_table ^ class_table ~name:"a" ~entry:"main" ~start:65535 512
    ^ class_table ~name:"b" ~entry:"main" ~start:65535 512
    ^ class_table ~name:"c" ~entry:"main" ~start:last 512 ~rest:"registrations = 32768\n"
  in
  Alcotest.(check bool) "2^32" true (Result.is_ok (Manifest.read ~path:"M" (app 2)));
  Alcotest.(check bool) "more" true (Result.is_error (Manifest.read ~path:"M" (app 3)))

(* Each refusal names the line of its key, or of the table that lacks one. *)
let manifests_refused () =
  List.iter
    (fun (text, reason) ->
      let outcome = build_app text in
      check_no_write outcome;
      check_outcome ~status:1 ~stdout:""
        ~stderr:("smlmc build: " ^ reason ^ "\n") outcome)
    [ ("process = 1\n", "app.toml:1:1: process is not a [[process]] table");
      (process_table ^ app_table ^ process_table, "app.toml:12:1: [[process]] name: two classes are named sum");
      ("app = 1\n" ^ process_table, "app.toml:1:1: app is not an [app] table");
      ("[app]\nmax_message_bytes = \"64\"\n" ^ process_table,
       "app.toml:2:1: [app] max_message_bytes is not an integer");
      ("[app]\nmax_message_bytes = 0\n" ^ process_table,
       "app.toml:2:1: [app] max_message_bytes is not from 1 to 256");
      ("[app]\nmax_message_bytes = 257\n" ^ process_table,
       "app.toml:2:1: [app] max_message_bytes is not from 1 to 256");
      (manifest ^ class_table ~name:"b" ~entry:"main" ~start:1 6,
       "app.toml:15:1: [[process]] stack_bytes is not a whole number of 4-byte words from 4 to 4294967292 bytes");
      ("[app]\nid = \"a\"\n" ^ process_table, "app.toml:2:1: [app] id: nothing in this smlmc acts on the key, so it is refused");
      ("[board]\n" ^ manifest, "app.toml:1:1: board: a manifest has no such key");
      (manifest ^ "mailbox_bytes = 6\n",
       "app.toml:11:1: [[process]] mailbox_bytes is not a whole number of 4-byte words from 4 to 4294967292 bytes");
      (manifest ^ "mailbox_bytes = 4294967296\n",
       "app.toml:11:1: [[process]] mailbox_bytes is not a whole number of 4-byte words from 4 to 4294967292 bytes");
      (manifest ^ "\"\\u001b[2J\" = 1\n",
       "app.toml:11:1: [[process]] \\027[2J: a manifest has no such key");
      (swapped ~from:"start = 1" ~into:"start = 65536",
       "app.toml:6:1: [[process]] start is not from 0 to 65535");
      (swapped ~from:"start = 1" ~into:"start = -1",
       "app.toml:6:1: [[process]] start is not from 0 to 65535");
      (swapped ~from:"start = 1" ~into:"start = 0\nslots = 0",
       "app.toml:7:1: [[process]] slots is not from 1 to 65535");
      (swapped ~from:"start = 1" ~into:"start = 1\nslots = 2",
       "app.toml:7:1: [[process]] slots is 2 and start is 1: a class starts a process in every slot, or with start = 0 in none");
      (swapped ~from:"\"sum\"" ~into:"\"case\"",
       "app.toml:4:1: [[process]] name: case is no name that a program can give a value: letters, digits, _ and ' from a letter on, and no reserved word, operator or built-in constructor");
      (swapped ~from:"\"sum\"" ~into:"\"a-b\"",
       "app.toml:4:1: [[process]] name: a-b is no name that a program can give a value: letters, digits, _ and ' from a letter on, and no reserved word, operator or built-in constructor");
      (swapped ~from:"\"sum\"" ~into:"\"true\"",
       "app.toml:4:1: [[process]] name: true is no name that a program can give a value: letters, digits, _ and ' from a letter on, and no reserved word, operator or built-in constructor");
      (swapped ~from:"\"sum\"" ~into:"\"div\"",
       "app.toml:4:1: [[process]] name: div is no name that a program can give a value: letters, digits, _ and ' from a letter on, and no reserved word, operator or built-in constructor");
      (manifest ^ "memory = \"dma\"\n", "app.toml:11:1: [[process]] memory is not \"normal\" or \"fast\"");
      (manifest ^ "memory = 1\n", "app.toml:11:1: [[process]] memory is not a string");
      (swapped ~from:"1024" ~into:"0",
       "app.toml:7:1: [[process]] stack_bytes is not a whole number of 4-byte words from 4 to 4294967292 bytes");
      (swapped ~from:"4096" ~into:"4294967296",
       "app.toml:8:1: [[process]] heap_space_bytes is not a whole number of 4-byte words from 4 to 4294967292 bytes");
      (swapped ~from:"= 64" ~into:"= 63",
       "app.toml:9:1: [[process]] scratch_bytes is not a whole number of 4-byte words from 0 to 4294967292 bytes");
      (swapped ~from:"1024" ~into:"\"1024\"", "app.toml:7:1: [[process]] stack_bytes is not an integer");
      (swapped ~from:"1024" ~into:"99999999999999999999",
       "app.toml:7:1: not TOML: 99999999999999999999 is not an integer within the supported range");
      (swapped ~from:"\"main\"" ~into:"\"main ()\"",
       "app.toml:5:1: [[process]] entry is not the name of a function");
      (manifest ^ "registrations = -1\n", "app.toml:11:1: [[process]] registrations is not from 0 to 65535");
      (manifest ^ "registrations = 65536\n", "app.toml:11:1: [[process]] registrations is not from 0 to 65535");
      (* 65,538 slots of 65,535 numbers each pass 2^32 by 65,534 *)
      (manifest ^ "mailbox_bytes = 1048576\nregistrations = 65535\n"
       ^ class_table ~name:"b" ~entry:"main" ~start:65535 512 ^ class_table ~name:"c" ~entry:"main" ~start:2 512,
       "app.toml:12:1: [[process]] registrations is 65535, and the app has 65538 process slots: the two may multiply to at most 4294967296");
      (* a comment of 4,000 lines, whose place a search by halves finds *)
      (manifest ^ String.concat "" (List.init 4000 (fun _ -> "#\n")) ^ "a = 1\n",
       "app.toml:4011:1: [[process]] a: a manifest has no such key");
      (* a value of more lines than the search passes: the refusal has no line *)
      (manifest ^ "a = [" ^ String.make 100 '\n' ^ "]\nmemory = 1\n",
       "app.toml: [[process]] a: a manifest has no such key");
      (manifest ^ "heartbeat_ms = 10\n",
       "app.toml:11:1: [[process]] heartbeat_ms: nothing in this smlmc acts on the key, so it is refused");
      (swapped ~from:"on_fault = \"stop\"" ~into:"on_fault = \"restart_app\"",
       "app.toml:10:1: [[process]] on_fault is not \"restart\", \"restart-app\" or \"stop\"");
      (manifest ^ "on_exit = \"restart-app\"\n",
       "app.toml:11:1: [[process]] on_exit is not \"restart\" or \"stop\"");
      (manifest ^ "on_exit = \"restart\"\n",
       "app.toml:11:1: [[process]] on_exit is not \"stop\", and a class that restarts states how often, as in restart_limit = 3 and restart_window_ms = 60000");
      (swapped ~from:"on_fault = \"stop\"" ~into:"on_fault = \"restart\"",
       "app.toml:10:1: [[process]] on_fault is not \"stop\", and a class that restarts states how often, as in restart_limit = 3 and restart_window_ms = 60000");
      (manifest ^ "restart_limit = 1\n",
       "app.toml:11:1: [[process]] restart_limit is stated without restart_window_ms: add restart_window_ms = 60000");
      (manifest ^ "restart_window_ms = 1\n",
       "app.toml:11:1: [[process]] restart_window_ms is stated without restart_limit: add restart_limit = 3");
      (manifest ^ "restart_limit = 0\nrestart_window_ms = 1\n",
       "app.toml:11:1: [[process]] restart_limit is not from 1 to 16");
      (manifest ^ "restart_limit = 17\nrestart_window_ms = 1\n",
       "app.toml:11:1: [[process]] restart_limit is not from 1 to 16");
      (manifest ^ "restart_limit = 1\nrestart_window_ms = 0\n",
       "app.toml:12:1: [[process]] restart_window_ms is not from 1 to 4294967295");
      (manifest ^ "restart_limit = 1\nrestart_window_ms = 4294967296\n",
       "app.toml:12:1: [[process]] restart_window_ms is not from 1 to 4294967295");
      (swapped ~from:"start = 1" ~into:"start = 0\nslots = 1\non_exit = \"restart\"",
       "app.toml:8:1: [[process]] on_exit is not \"stop\", and a class with start = 0 restarts no process");
      (manifest ^ "[[route]]\nname = \"a\"\n",
       "app.toml:11:1: route: nothing in this smlmc acts on the key, so it is refused");
      (manifest ^ "\n# start\nregistration = 1\n",
       "app.toml:13:1: [[process]] registration: a manifest has no such key");
      (* lines that a string holds are no keys *)
      ("[app]\nmax_message_bytes = 64\n[[process]]\nentry = \"\"\"\nstart = 1\n\"\"\"\nstart = -1\n",
       "app.toml:7:1: [[process]] start is not from 0 to 65535") ];
  let with_stack bytes : Manifest.t =
    let read = Result.get_ok (Manifest.read ~path:"M" manifest) in
    let classes =
      List.map
        (fun (stated : Manifest.process_class) -> { stated with stack_bytes = Some bytes })
        read.classes
    in
    { read with classes }
  in
  let source = "fun main () = 7\n" in
  (match Driver.app Driver.chosen ~kinds:(Kinds.release ()) ~path:"p.sml" source
           ~manifest:(with_stack 0) with
   | Error (Refused messages) ->
     Alcotest.(check (list string)) "a stack below the entry's frame"
       [ "process class sum: stack_bytes is 0, and the frame of its entry function alone needs 4" ]
       messages
   | Error (Internal _) | Ok _ -> Alcotest.fail "not refused");
  (* a test one step with its branch keeps x and y up to it, two slots
     more than the stack has, so the app is built again without *)
  let held =
    "fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
     fun main () =\n\
    \  let val x = g 3 val y = g 4 val below = x < y val a = g 5 val b = g 6\n\
    \  in if below then a + b else a - b end\n"
  in
  let built options stack_bytes =
    match
      Driver.app options ~kinds:(Kinds.release ()) ~path:"p.sml" held
        ~manifest:(with_stack stack_bytes)
    with
    | Ok _ -> true
    | Error (Refused _) -> false
    | Error (Internal why) -> Alcotest.fail why
  in
  let apart : Driver.options = { Driver.chosen with branches = Compare_then_branch } in
  Alcotest.(check (pair bool bool)) "a stack of the smaller frame" (true, true)
    (built Driver.chosen 24, built apart 24);
  Alcotest.(check (pair bool bool)) "a stack below it" (false, false)
    (built Driver.chosen 20, built apart 20);
  check_outcome ~status:1 ~stdout:"" ~stderr:"smlmc build: cannot read the manifest: No such file or directory\n"
    (run [ ("p.sml", source) ] [ "build"; "app.toml"; "p.sml"; "p.img" ])

let lock_body =
  "\n[kind.door]\nends = [\"open\"]\ndefault_end = \"open\"\n\
   [kind.door.operations]\nset = { form = \"call\", price = 1 }\n"

let lock_kinds = "structure = \"Lock\"" ^ lock_body

(* A product's kinds are judged before the manifest and the source are read,
   and name the file at fault. *)
let kinds_judged () =
  let source = ("p.sml", "fun main () = 7\n") in
  let build ?(files = [ ("lock.toml", lock_kinds); source ]) kinds =
    run files ("build" :: List.concat_map (fun path -> [ "--kinds"; path ]) kinds @ [ "p.sml"; "p.img" ])
  in
  let contents (outcome : Cli.outcome) =
    match outcome.output with
    | Image { sources; image; _ } -> (sources, image.contents)
    | Nothing | File _ | Files _ -> Alcotest.fail outcome.stderr
  in
  Alcotest.(check (pair (list string) string))
    "the image" ([ "lock.toml"; "p.sml" ], snd (contents (build []))) (contents (build [ "lock.toml" ]));
  let refused ?(status = 1) ?files stderr kinds =
    let outcome = build ?files kinds in
    check_outcome ~status ~stdout:"" ~stderr:("smlmc build: " ^ stderr ^ "\n") outcome;
    check_no_write outcome
  in
  refused ~files:[ ("a.toml", lock_kinds ^ "drive = 1\n") ]
    "a.toml:7:1: [kind.door.operations] drive is not a table" [ "a.toml" ];
  refused ~files:[ ("a.toml", lock_kinds); ("b.toml", lock_kinds) ]
    "b.toml: structure Lock: another of the files has a structure Lock" [ "a.toml"; "b.toml" ];
  refused ~files:[ ("a.toml", String.make 8193 '#') ] "a.toml is larger than 8192 bytes" [ "a.toml" ];
  refused "cannot read a\\010b: No such file or directory" [ "a\nb" ];
  let files =
    List.init 16 (fun i ->
        (Printf.sprintf "%d.toml" i, Printf.sprintf "structure = \"L%d\"" i ^ lock_body))
  in
  Alcotest.(check int) "16 files" 0 (build ~files:(source :: files) (List.map fst files)).status;
  refused ~status:2 "more than 16 files of kinds" (List.init 17 string_of_int);
  Alcotest.(check int) "one file twice" 2 (build [ "lock.toml"; "lock.toml" ]).status

(* smlmc kinds writes the files of the release's kinds and of a product's, whose
   names are its own, into the directory, and nothing where a declaration is
   refused. *)
let kinds_written () =
  let names ?(files = [ ("lock.toml", lock_kinds) ]) arguments =
    match (run files ("kinds" :: arguments)).output with
    | Files { sources; files } ->
      List.iter
        (fun (file : Cli.file) ->
          Alcotest.(check string) "its role" (Filename.basename file.path) (Cli.role_word file.role))
        files;
      (sources, List.map (fun (file : Cli.file) -> file.path) files)
    | Nothing | File _ | Image _ -> Alcotest.fail "no files"
  in
  let shared = [ "out/smlm_kinds.h"; "out/smlm_kinds.c"; "out/smlm_kinds_fake.h"; "out/smlm_kinds_fake.c";
      "out/smlm_kinds.table" ] in
  let released =
    [ "out/smlm_kind_Analog_input.h"; "out/smlm_kind_ColorLed_strip.h"; "out/smlm_kind_Pin_input.h"; "out/smlm_kind_Pin_output.h";
      "out/smlm_kind_Pwm_output.h"; "out/smlm_kind_Stream_reader.h"; "out/smlm_kind_Stream_writer.h" ]
  in
  let paths = Alcotest.(pair (list string) (list string)) in
  Alcotest.check paths "the release's" ([], released @ shared) (names [ "out" ]);
  Alcotest.check paths "with a product's"
    ([ "lock.toml" ], List.sort compare ("out/smlm_kind_Lock_door.h" :: released) @ shared)
    (names [ "--kinds"; "lock.toml"; "out" ]);
  let refused ?(files = [ ("lock.toml", lock_kinds) ]) ~status ~stderr arguments =
    let outcome = run files ("kinds" :: arguments) in
    check_outcome ~status ~stdout:"" ~stderr:(stderr ^ "\n") outcome;
    check_no_write outcome
  in
  List.iter
    (fun arguments ->
      refused ~status:2 ~stderr:"usage: smlmc kinds [--kinds KINDS]... DIRECTORY" arguments)
    [ []; [ "a"; "b" ]; [ "--kinds"; "lock.toml" ]; [ "--listing"; "l"; "out" ]; [ "--fake"; "out" ] ];
  refused ~status:2 ~stderr:"smlmc kinds: more than 16 files of kinds"
    (List.concat (List.init 17 (fun i -> [ "--kinds"; string_of_int i ])) @ [ "out" ]);
  refused ~status:1 ~stderr:"smlmc kinds: cannot read a.toml: No such file or directory"
    [ "--kinds"; "a.toml"; "out" ];
  refused ~status:1
    ~files:[ ("lock.toml", lock_kinds); ("b.toml", "structure = \"B;\"\n") ]
    ~stderr:
      "smlmc kinds: b.toml:1:1: structure: B; is no name: at most 32 letters, digits and _ from a letter on"
    [ "--kinds"; "lock.toml"; "--kinds"; "b.toml"; "out" ]

(* No text stops the reader: texts that made the TOML library raise what it
   does not document, nesting as deep as the bound allows, and texts of TOML's
   own words in every order a fixed seed gives, whole and spliced into a
   manifest. *)
let any_manifest_answered () =
  let answered text = match Manifest.read ~path:"M" text with Ok _ | Error _ -> () in
  List.iter
    (fun (text, start) ->
      match Manifest.read ~path:"M" text with
      | Error reason -> Alcotest.(check bool) reason true (String.starts_with ~prefix:start reason)
      | Ok _ -> Alcotest.fail "read")
    [ ("a.b = 1\n[[a]]\n", "M:2:1: not TOML: "); ("[process.x]\n[[process]]\n", "M:2:1: not TOML: ");
      ("a = \"\"\"x\"", "M:1:1: not TOML: ") ];
  answered ("a = " ^ String.make (Toml_table.max_bytes - 4) '[');
  answered (String.concat "." (List.init (Toml_table.max_bytes / 2) (fun _ -> "a")));
  let words =
    [| "["; "]"; "[["; "]]"; "{"; "}"; "="; "."; ","; "\n"; "\""; "\"\"\""; "'"; "'''"; "\\";
       "#"; "process"; "name"; "entry"; "start"; "slots"; "memory"; "\"fast\""; "stack_bytes"; "a"; "0x"; "1"; "-"; "1e9";
       "true"; "inf"; "1979-05-27"; "T07:32:00Z"; "\\u00"; "\255"; "\000"; " " |]
  in
  let random = Random.State.make [| 83 |] in
  for _ = 1 to 100_000 do
    let count = 1 + Random.State.int random 12 in
    let text =
      String.concat ""
        (List.init count (fun _ -> words.(Random.State.int random (Array.length words))))
    in
    answered text;
    let at = Random.State.int random (String.length manifest) in
    answered
      (String.sub manifest 0 at ^ text
      ^ String.sub manifest at (String.length manifest - at))
  done

(* The image an answer writes. *)
let image (outcome : Cli.outcome) =
  match outcome.output with
  | Image { sources; image; kinds; beside } ->
    Alcotest.(check (list string)) "sources" [ "p.sml" ] sources;
    Alcotest.(check string) "path" "p.img" image.path;
    Alcotest.(check string) "role" "IMAGE" (Cli.role_word image.role);
    Alcotest.(check bool) "nothing beside it" true (List.is_empty beside);
    Alcotest.(check bool) "no table of kinds" true (Option.is_none kinds);
    image.contents
  | Nothing | File _ | Files _ -> Alcotest.fail "no image to write"

(* The class of a program built with no project file, whose [main] takes a unit and
   whose calls are as deep as [depth]. *)
let default_class (depth : Call_depth.depth) : Container.process_class =
  let stack_bytes =
    if Option.is_none depth.unbounded then 4 * depth.words else Budget.default_stack_bytes
  in
  { entry = 0; start = 1; slots = 1; memory = Normal; mailbox = None; restart = None;
    stack_bytes;
    heap_space_bytes = Budget.default_memory_bytes - Budget.default_scratch_bytes - stack_bytes;
    scratch_bytes = Budget.default_scratch_bytes; needs = [] }

(* What a listing opens with for such a program, [stack] its line of the stack and
   [heap] the bytes of its heap. *)
let default_project ~heap stack =
  "project file\n\
   [app]\n\
   max_message_bytes = 64           # default\n\
   \n\
   [[process]]\n\
   name = \"main\"                    # default\n\
   entry = \"main\"                   # default\n\
   start = 1                        # default\n\
   slots = 1                        # default\n\
   memory = \"normal\"                # default\n\
   " ^ stack ^ "\n\
   heap_space_bytes = " ^ heap ^ "         # default, 90112 bytes shared among 1 slot\n\
   scratch_bytes = 1024             # default\n\
   # mailbox_bytes: none, since no operation of the program uses a mailbox of the class\n\
   # registrations: none, since no operation of the program uses a mailbox of the class\n\
   on_fault = \"stop\"                # default\n\
   on_exit = \"stop\"                 # default\n\
   # restart_limit, restart_window_ms: none, since the class never restarts\n\
   \n"

(* The refusal of a program without [main]. *)
let no_main =
  "the build has no project file, so the entry is main, and the program has no function main: \
   write a project file with [[process]] and under it entry = \"NAME\", the function that the \
   process starts at"

(* The function table and the code section of the image smlmc build
   writes of [text]: the driver's, which that image holds in their
   container. *)
let sections text =
  match Driver.program Driver.chosen ~path:"p.sml" text with
  | Error _ -> Alcotest.fail "the driver refused the program"
  | Ok compiled ->
    let sections = Driver.sections compiled in
    Alcotest.(check string)
      "the image is the sections in their container"
      (Container.write sections (Result.get_ok (Shape_section.write [])) ~schemas:Schema_section.empty ~constants:"" ~message_limit:64 ~classes:[ default_class (List.hd (Driver.depths compiled)) ])
      (image (build_text text));
    (sections.function_table, sections.code_section)

(* The driver's refusal of [text], which breaks a rule the driver checks
   and so builds no image, as one text. *)
let refusal text =
  match Driver.program Driver.chosen ~path:"p.sml" text with
  | Error (Refused lines) -> String.concat "\n" lines
  | Error (Internal text) -> Alcotest.fail ("internal: " ^ text)
  | Ok _ -> Alcotest.fail "the driver built a program it must refuse"

(* [builds name text]: the driver builds [text]. *)
let builds name text =
  match Driver.program Driver.chosen ~path:"p.sml" text with
  | Ok _ -> ()
  | Error (Refused lines) ->
      Alcotest.failf "%s: refused: %s" name (String.concat "\n" lines)
  | Error (Internal text) -> Alcotest.failf "%s: internal: %s" name text

(* A region's limit is any expression of an integer type, evaluated where
   the block stands: a literal, a top-level name, a local one, an argument,
   a computation and a value of any width build, and the limit is refused
   only for its type or for naming the region it opens, which is not in
   scope there. *)
let region_limits () =
  let main = " fun main () = f 64" in
  List.iter
    (fun (name, text) -> builds name (text ^ main))
    [ ("named count", "val size = 4 * 1024 fun f (_ : int) = region r limit size in 0 end");
      ( "qualified count",
        "structure S = struct val size = 0w64 end fun f (_ : int) = region r \
         limit S.size in 0 end" );
      ( "largest count",
        "val size : u32 = 0wxFFFFFFFF fun f (_ : int) = region r limit size in 0 end" );
      ( "a 64-bit count",
        "val size : i64 = 4294967296 fun f (_ : int) = region r limit size in 0 end" );
      ("a negative count", "val size = ~1 fun f (_ : int) = region r limit size in 0 end");
      ("a local name", "fun f (_ : int) = let val n = 64 in region r limit n in 0 end end");
      ("an argument", "fun f n = region r limit n in 0 end");
      ("a computed count", "fun f n = region r limit n * 2 + 16 in 0 end") ];
  List.iter
    (fun (text, expected) ->
      Alcotest.(check string) text expected (refusal (text ^ main)))
    [ ( "val size = \"64\" fun f (_ : int) = region r limit size in 0 end",
        "p.sml:1:50: the limit of this `region` block cannot be of type string" );
      ( "fun f (_ : int) = region r limit r in 0 end",
        "p.sml:1:34: this name is not bound" ) ]

(* A program that uses a region passes typing, Mono and Lower and builds,
   unless a stage refuses it: the entry's absence, or lowering, which
   places no object that has no storage of its own. *)
let region_programs_pass_lowering () =
  let no_object constructor instance =
    Printf.sprintf
      "`%s` of the datatype instance %s builds no object: its values fill \
       slots or are one object of the image, so they have no storage of \
       their own and need no placement; write the expression without `at`"
      constructor instance
  in
  let eight = "(1, 2, 3, 4, 5, 6, 7, 8)" in
  let box = "datatype 'a box = Box of 'a | Empty\n" in
  let place = "fun f x = region r limit 64 in (Box x at r; 0) end\n" in
  List.iter
    (fun (name, expected, text) ->
      Alcotest.(check string) name expected (refusal text))
    [ ( "no entry",
        no_main,
        "fun f (x : int) = region r limit 64 in x end" );
      ( "a constructor of a unit payload",
        "p.sml:2:41: " ^ no_object "Sentinel" "s",
        "datatype s = Sentinel of unit | Big of int * int\n\
         fun f (x : int) = region r limit 64 in (Sentinel () at r; x) end\n\
         fun main () = f 1" );
      ( "a flat constructor",
        "p.sml:2:41: " ^ no_object "A" "t",
        "datatype t = A of int | B of int\n\
         fun f (x : int) = region r limit 64 in (A x at r; x) end\n\
         fun main () = f 1" );
      ( "the same function at a flat instance",
        "p.sml:2:33: " ^ no_object "Box" "box [int]",
        box ^ place ^ "fun main () = f " ^ eight ^ " + f 1" ) ];
  builds "a polymorphic function at a boxed instance"
    (box ^ place ^ "fun main () = f " ^ eight)

let build_writes_the_image () =
  let read, last_limit = reader [ ("p.sml", two_sums) ] in
  let outcome = Cli.run ~read [ "build"; "p.sml"; "p.img" ] in
  check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
  Alcotest.(check (option int))
    "read limit" (Some Parse.max_source_bytes) !last_limit;
  Alcotest.(check string)
    "the same source, the same bytes" (image outcome)
    (image (build_text two_sums));
  let functions, code = sections two_sums in
  (* main and sum, a word each *)
  Alcotest.(check int) "function table" 8 (String.length functions);
  match Dis.disassemble code with
  | Ok _ -> ()
  | Error refusal -> Alcotest.fail (Dis.describe refusal)

(* A top-level value is computed at build time: the code of main loads the sum
   5050 and calls nothing, so the loop that computed it is not in the image. *)
let build_computes_top_level_values () =
  let text =
    "val total =\n\
    \  let fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
    \  in sum (100, 0) end\n\
     fun main () = total\n"
  in
  let _, code = sections text in
  match Dis.disassemble code with
  | Error refusal -> Alcotest.fail (Dis.describe refusal)
  | Ok listing ->
      let lines = String.split_on_char '\n' listing in
      let calls line =
        String.starts_with ~prefix:"CALL" line
        || String.starts_with ~prefix:"TAILCALL" line
      in
      Alcotest.(check bool) "no call" false (List.exists calls lines);
      Alcotest.(check bool)
        "the sum loaded" true
        (List.exists
           (fun line ->
             String.starts_with ~prefix:"LI " line
             && String.ends_with ~suffix:",5050" line)
           lines)

(* [text] refused with [diagnostics], each on a line of its own. *)
let build_refuses_each text diagnostics () =
  let line diagnostic = "smlmc build: " ^ diagnostic ^ "\n" in
  let outcome = build_text text in
  check_outcome ~status:1 ~stdout:""
    ~stderr:(String.concat "" (List.map line diagnostics))
    outcome;
  check_no_write outcome

let build_refuses text diagnostic = build_refuses_each text [ diagnostic ]

(* Every match the program gets wrong, in source order. *)
let every_match_refusal =
  build_refuses_each
    "fun f (x : int option) = case x of SOME y => y\n\
     fun g b = case b of true => 0 | false => 1 | _ => 2\n\
     fun main () = f NONE + g true\n"
    [ "p.sml:1:26: this match is not exhaustive: no rule matches NONE";
      "p.sml:2:46: this rule is redundant: the rules before it match every \
       value it matches" ]

(* A function of 257 values live at once, a0 to a256, called twice so that
   the diagnostic names it. *)
let wide_text =
  let names = List.init 257 (Printf.sprintf "a%d") in
  Printf.sprintf "fun f (x : int) =\n let\n%s\n in\n  %s\n end\nfun main () = f 1 + f 2\n"
    (String.concat "\n"
       (List.mapi (fun index name -> Printf.sprintf "  val %s = x - %d" name index) names))
    (String.concat " + " names)

(* A loop whose jump back spans more than 32,768 bytes, ten for each of its
   additions and the constant it loads, called twice so that the diagnostic
   names f.  The constants differ, so the loop cannot hold them. *)
let far_branch_text =
  let binding index = Printf.sprintf "val a%d = a%d + %d" (index + 1) index (100_000 + index) in
  Printf.sprintf
    "fun f (n : int, a0 : int) =\n  if n = 0 then a0 else let %s in f (n - 1, a3500) end\n\
     fun main () = f (3, 0) + f (4, 0)\n"
    (String.concat "\n" (List.init 3_500 binding))

let refusals =
  [ ("parse", "fun main () = (\n",
     "p.sml:2:1: syntax error: the end of the text is not expected here");
    ("type", "fun main () = 1 + true\n",
     "p.sml:1:15: type mismatch in the argument of an application: expected \
      int * int, found int * bool");
    ("match check",
     "fun f (x : int option) = case x of SOME y => y\nfun main () = f NONE\n",
     "p.sml:1:26: this match is not exhaustive: no rule matches NONE");
    ("guard not bool",
     "fun f (x : int) = case x of y if y => 1 | _ => 2\nfun main () = f 3\n",
     "p.sml:1:34: type mismatch in a guard: expected bool, found int");
    ("exhaustive only with a guard",
     "fun f (b : bool) = case b of true if b => 0 | false => 1\n\
      fun main () = f true\n",
     "p.sml:1:20: this match is not exhaustive: no rule matches true");
    ("guard after a covering rule",
     "fun g (b : bool) = case b of _ => 0 | true if b => 1\n\
      fun main () = g true\n",
     "p.sml:1:39: this rule is redundant: the rules before it match every \
      value it matches");
    ("clause guard ending at =",
     "fun f x if x = 0 = 1\n  | f _ = 2\nfun main () = f 3\n",
     "p.sml:1:9: the guard of a `fun` clause ends at its first `=` outside \
      parentheses, and another `=` follows it: parenthesize a guard that \
      compares with `=`, as in `fun f x if (x = 0) = ...`, or a body that \
      does");
    (* g is called once in the source, inside a guard, which match
       compilation copies onto each path that reaches its rule: two here
       under either column choice, one in the next under the heuristic
       (it tests y first) and two under leftmost.  Either way g is
       refused, whatever the copies come to. *)
    ("call limit in a copied guard",
     "fun g (a : int, b : int, c : int, d : int, e : int, f : int, h : int, \
      i : int, j : int, k : int, l : int, m : int, n : int) = \
      a + b + c + d + e + f + h + i + j + k + l + m + n > 0\n\
      fun f (x : bool, y : bool) = case (x, y) of (true, true) => 0 \
      | (_, _) if g (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13) => 1 | _ => 2\n\
      fun main () = f (true, false)\n",
     "p.sml:1:5: g takes 13 argument words, more than the 12 a call passes; \
      pass some of them in a datatype");
    ("call limit in a guard copied once",
     "fun g (a : int, b : int, c : int, d : int, e : int, f : int, h : int, \
      i : int, j : int, k : int, l : int, m : int, n : int) = \
      a + b + c + d + e + f + h + i + j + k + l + m + n > 0\n\
      fun f (x : bool, y : bool) = case (x, y) of (true, true) => 0 \
      | (_, true) => 1 \
      | (_, _) if g (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13) => 2 | _ => 3\n\
      fun main () = f (true, false)\n",
     "p.sml:1:5: g takes 13 argument words, more than the 12 a call passes; \
      pass some of them in a datatype");
    ("evaluator", "val x = 1 div 0\nfun main () = x\n",
     "fault DivideByZero at p.sml:1:9, in the declaration at p.sml:1:1");
    ("free type variable", "val f = (fn x => x) (fn y => y)\nfun main () = 0\n",
     "p.sml:1:5: the type 'a -> 'a of this top-level binding is not fixed by its \
      declaration; an annotation is needed, or a function written `fun f x = ...`, \
      which generalizes");
    ("entry", "fun f () = 1\n", no_main);
    ("frame limit", wide_text, "f.1 needs more than the 256 slots a frame holds");
    ("branch limit", far_branch_text,
     "p.sml:1:5: f.1 is too large: a branch of its code reaches past the \
      -32768 to 32767 bytes a branch spans; split the function") ]

(* The verifier is handed the kinds that an image needs, beside the image: the
   layout's magic and count, the kind's identification and count of operations,
   and its operation of one word, for one unit. *)
let build_hands_over_kinds () =
  let source = "fun main ({led : Pin.output}, _ : int Process.mailbox) : unit = Pin.set (led, true)\n" in
  check_outcome ~status:1 ~stdout:""
    ~stderr:
      "smlmc build: app.toml:1:9: [devices] lamp: no entry of the program takes a device of this name, only \
       led (Pin.output)\n"
    (build_app ~source ("devices.lamp = \"D7\"\n" ^ manifest));
  match (build_app ~source ("[devices]\nled = \"D7\"\n" ^ manifest)).output with
  | Image { kinds = Some { path; contents; role }; _ } ->
    Alcotest.(check string) "path" "p.img.kinds" path;
    Alcotest.(check string) "role" "the verifier's table of kinds" (Cli.role_word role);
    Alcotest.(check int) "bytes" 24 (String.length contents);
    Alcotest.(check string) "header" "SMKT\001\000\000\000" (String.sub contents 0 8);
    Alcotest.(check string) "operation" "\001\000\000\000\001\000\000\001" (String.sub contents 16 8)
  | Image { kinds = None; _ } | Nothing | File _ | Files _ -> Alcotest.fail "no table of kinds"

(* PLACES has the needs and the classes in the image's order, the devices of a
   class by their labels, with the lines of a file that states them otherwise;
   0 is for what the file leaves out. *)
let build_writes_the_places () =
  let source =
    "fun lamp ({red : Pin.output, green : Pin.output}, inbox : int Process.mailbox) : unit = \
     (Pin.set (red, true); Pin.set (green, Process.receive inbox = 1))\n\
     fun fan ({motor : Pin.output}, _ : int Process.mailbox) : unit = Pin.set (motor, true)\n"
  in
  let project =
    "# Two processes.\n\
     [[process]]\n\
     entry = \"lamp\"\n\
     heap_space_bytes = 4096\n\
     mailbox_bytes = 640\n\
     [devices]\n\
     red = \"D7\"\n\
     motor = { at = \"D9\", end = \"high\" }\n\
     green = \"D8\"\n\
     \n\
     [[process]]\n\
     name = \"cooling\"\n\
     entry = \"fan\"\n\
     stack_bytes = 512\n"
  in
  let places files args =
    let { Cli.output; stderr; _ } = run files ("build" :: "--places" :: "p.places" :: args) in
    match output with
    | Image { beside = [ { role; path; contents } ]; _ } ->
      Alcotest.(check string) "role" "PLACES" (Cli.role_word role);
      Alcotest.(check string) "path" "p.places" path;
      contents
    | Image _ | Nothing | File _ | Files _ -> Alcotest.fail ("no places to write: " ^ stderr)
  in
  Alcotest.(check string) "two classes"
    "need 9 Pin.output green D8\n\
     need 7 Pin.output red D7\n\
     need 8 Pin.output motor D9\n\
     class 2 1 lamp\n\
     size 0 20 stack_bytes\n\
     size 4 4096 heap_space_bytes\n\
     size 0 1024 scratch_bytes\n\
     size 5 640 mailbox_bytes\n\
     class 11 1 cooling\n\
     size 14 512 stack_bytes\n\
     size 0 82284 heap_space_bytes\n\
     size 0 1024 scratch_bytes\n\
     size 0 512 mailbox_bytes\n"
    (places [ ("p.sml", source); ("app.toml", project) ] [ "app.toml"; "p.sml"; "p.img" ]);
  Alcotest.(check string) "no project file"
    "class 0 1 main\n\
     size 0 4096 stack_bytes\n\
     size 0 84992 heap_space_bytes\n\
     size 0 1024 scratch_bytes\n"
    (places [ ("p.sml", two_sums) ] [ "p.sml"; "p.img" ])

let build_refuses_inputs () =
  let input_refused args stderr =
    check_outcome ~status:1 ~stdout:"" ~stderr (run [] args)
  in
  input_refused [ "build"; "none.sml"; "p.img" ]
    "smlmc build: cannot read the source: No such file or directory\n";
  check_outcome ~status:1 ~stdout:""
    ~stderr:
      (Printf.sprintf "smlmc build: the source is larger than %d bytes\n"
         Parse.max_source_bytes)
    (run [ ("p.sml", String.make (Parse.max_source_bytes + 1) ' ') ]
       [ "build"; "p.sml"; "p.img" ]);
  let long_path = String.make (Driver.max_path_bytes + 1) 'p' in
  check_outcome ~status:1 ~stdout:""
    ~stderr:
      (Printf.sprintf "smlmc build: the source path is longer than %d bytes\n"
         Driver.max_path_bytes)
    (run [ (long_path, two_sums) ] [ "build"; long_path; "p.img" ]);
  let overlap args =
    check_outcome ~status:2 ~stdout:""
      ~stderr:
        "smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or \
         one names another's .partial file\n"
      (run [ ("p.sml", two_sums) ] ("build" :: args))
  in
  overlap [ "p.sml"; "p.sml" ];
  overlap [ "--listing"; "p.sml"; "p.sml"; "p.img" ];
  overlap [ "--listing"; "p.img"; "p.sml"; "p.img" ];
  overlap [ "p.sml"; "p.img"; "--listing"; "p.img" ];
  overlap [ "--places"; "p.lst"; "p.sml"; "p.img"; "--listing"; "p.lst" ]

(* The listing of [two_sums].  Its size report
   checked by hand against the code part: main.0 is two LIs and two
   CALLs of four bytes each, an ADDO and a RET of three, 22 bytes; sum.1 is
   27 bytes (JEQI 5, then the recursive arm the test falls into, ADDOI 5,
   CALL 4, ADDO 3, RET 3, then the other, LI 4, RET 3); the code section has
   49 bytes; the function table 2 words of 4 bytes, 8 bytes; both 57; and
   admission maps the 27 bytes of the larger function in 4.  Every instruction
   has its source chain, one location until an inliner exists. *)
let two_sums_listing =
  "slots\n\
   fun main.0 : frame 4\n\
  \  block 0 ():\n\
  \    move 1 <- 3:int.0\n\
  \    let t.2@1 = call sum.1 (3:int) record 0 roots {}\n\
  \    move 3 <- 4:int.0\n\
  \    let t.3@3 = call sum.1 (4:int) record 2 roots {}\n\
  \    let t.4@1 = add@int t.2 t.3\n\
  \    return 1 x1\n\
   fun sum.1 : frame 3\n\
  \  block 0 (n.5@0):\n\
  \    branch eq@int n.5 0:int\n\
  \  block 1 ():\n\
  \    move 0 <- 0:int.0\n\
  \    return 0 x1\n\
  \  block 2 ():\n\
  \    let t.7@2 = sub@int n.5 1:int constant added\n\
  \    let t.8@2 = call sum.1 (t.7) record 1 roots {}\n\
  \    let t.9@0 = add@int n.5 t.8\n\
  \    return 0 x1\n\
   code\n\
   function 0 main.0: entry 0, 22 bytes, last slot 3\n\
  \     0  01 01 03 00        LI r1,3                  ; p.sml:2:15 in main\n\
  \     4  20 00 01 00        CALL r0,1                ; p.sml:2:15 in main\n\
  \     8  01 03 04 00        LI r3,4                  ; p.sml:2:23 in main\n\
  \    12  20 02 01 00        CALL r2,1                ; p.sml:2:23 in main\n\
  \    16  11 01 03           ADDO r1,r3               ; p.sml:2:15 in main\n\
  \    19  22 01 01           RET r1,1                 ; p.sml:2:15 in main\n\
   function 1 sum.1: entry 22, 27 bytes, last slot 2\n\
  \    22  b2 00 00 14 00     JEQI r0,0,+20            ; p.sml:1:30 in sum\n\
  \    27  b4 02 00 ff ff     ADDOI r2,r0,65535        ; p.sml:1:57 in sum\n\
  \    32  20 01 01 00        CALL r1,1                ; p.sml:1:52 in sum\n\
  \    36  11 00 02           ADDO r0,r2               ; p.sml:1:48 in sum\n\
  \    39  22 00 01           RET r0,1                 ; p.sml:1:48 in sum\n\
  \    42  01 00 00 00        LI r0,0                  ; p.sml:1:27 in sum\n\
  \    46  22 00 01           RET r0,1                 ; p.sml:1:27 in sum\n\
   placement\n\
   message limit 64 bytes\n\
   size\n\
   function 0 main.0: 22 bytes\n\
   function 1 sum.1: 27 bytes\n\
   duplicate function bytes: 0\n\
   code section: 49 bytes\n\
   function table: 2 words, 8 bytes\n\
   root-map table: 0 entries, 0 bytes\n\
   all three: 57 bytes\n\
   admission's working memory: 4 bytes\n\
   inlining\n\
   functions made as copies: 0\n\
   functions as code\n\
   function main.0 = main\n\
   function sum.1 = sum\n"

(* The listing goes to LISTING, wherever the option stands, and asking
   for it changes no byte of the sections. *)
let build_writes_a_listing () =
  let plain = image (build_text two_sums) in
  List.iter
    (fun args ->
      let outcome = run [ ("p.sml", two_sums) ] ("build" :: args) in
      check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
      match outcome.output with
      | Image { image; beside = [ listing ]; _ } ->
        Alcotest.(check string) "image" plain image.contents;
        Alcotest.(check string) "listing path" "p.lst" listing.path;
        Alcotest.(check string) "listing" (default_project ~heap:"84992"
             "stack_bytes = 4096               # default, since nothing bounds the calls: the call at \
              p.sml:1:52 runs sum.1 again before it returns"
           ^ two_sums_listing) listing.contents
      | Image _ | Nothing | File _ | Files _ ->
        Alcotest.fail "no listing to write")
    [ [ "--listing"; "p.lst"; "p.sml"; "p.img" ];
      [ "p.sml"; "p.img"; "--listing"; "p.lst" ] ]

(* A program that allocates in the heap (a ref and a closure), in a
   region (a constructor written [at r]), in a region nested in it (an
   array of [Array.newIn]) and checked there ([Array.tryNewIn]). *)
let placements =
  "datatype t = Nil | Cons of int * t\n\
   fun apply (g : int -> int, x : int) = g x\n\
   fun f (n : int) =\n\
  \  let val h = ref n in\n\
  \    region r limit 256 in\n\
  \      let val c = Cons (n, Nil) at r in\n\
  \        region s limit 128 in\n\
  \          let val a = Array.newIn (s, n, 1) in\n\
  \            case Array.tryNewIn (s, n, 2) of\n\
  \              SOME b => Array.length a + Array.length b\n\
  \            | NONE => 0\n\
  \          end\n\
  \        end + (case c of Cons (x, _) => x | Nil => 0)\n\
  \      end\n\
  \    end + apply (if !h = 3 then fn x => x + !h else fn x => x, 1)\n\
  \  end\n\
   fun main () = f 3\n"

(* The placement part of the listing of [text] built from [path]. *)
let placement_part ~path text =
  let outcome = run [ (path, text) ] [ "build"; "--listing"; "p.lst"; path; "p.img" ] in
  check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
  match outcome.output with
  | Image { beside = [ listing ]; _ } -> (
    let lines = String.split_on_char '\n' listing.contents in
    let rec after = function
      | "placement" :: rest -> rest
      | _ :: rest -> after rest
      | [] -> Alcotest.fail "the listing has no placement part"
    in
    let rec before acc = function
      | "message limit 64 bytes" :: _ -> List.rev acc
      | line :: rest -> before (line :: acc) rest
      | [] -> Alcotest.fail "the placement part has no end"
    in
    String.concat "\n" (before [] (after lines)))
  | Image _ | Nothing | File _ | Files _ ->
    Alcotest.fail "no listing to write"

(* Each allocation site and closure site of [placements] by its PC, checked
   by hand against the code part: the ref's and the closure's ALLOCs go to
   the heap, the constructor's ALLOCR to r, the array's ALLOCRN to s and
   the checked array's TRYALLOCRN to s; the closure, one of two functions f
   may give apply, is called through its value in apply.  A build written
   twice writes the same report. *)
let placement_report () =
  let part = placement_part ~path:"p.sml" placements in
  Alcotest.(check string) "placement report"
    "     7  the heap: no region named, 8 bytes ; p.sml:4:15 in f\n\
    \    26  the region of the block at 5:5: named by the program, 12 bytes ; p.sml:6:19 in f\n\
    \    45  the region of the block at 7:9: named by the program, length computed \
     ; p.sml:8:23 in f\n\
    \    58  the region of the block at 7:9: named by the program, checked, length computed \
     ; p.sml:9:18 in f\n\
    \   110  closure call ; p.sml:2:39 in apply\n\
    \   143  the heap: no region named, 8 bytes, closure of 1 capture ; p.sml:15:33 in f"
    part;
  Alcotest.(check string) "the same twice" part
    (placement_part ~path:"p.sml" placements)

(* A program that allocates in the heap an array of ints and an array of
   units, whose elements take no word; a constructor in its caller's
   region, from a function [build] that is passed the region; a ref in a
   region from inside a while loop; a closure built in a region; and a
   constructor from [mk], which is small, so each of its four calls has a
   copy.  [build] takes a region, so its two calls are kept. *)
let more_placements =
  "datatype t = Nil | Cons of int * t\n\
   fun build (buf : region, n : int) = Cons (n, Nil) at buf\n\
   fun mk (a, b, k) = (b, a, Cons (k, Nil))\n\
   fun f (n : int) =\n\
  \  let val a = Array.array (n, 1)\n\
  \      val z = Array.array (n, ())\n\
  \      val (i, _, c1) = mk (n, 1, Array.sub (a, 0)) val (_, _, c2) = mk (2, n, Array.sub (a, 1))\n\
  \      val (w, _, _) = mk (0w3, 0w4, 1) val (_, _, _) = mk (0w5, 0w6, 2)\n\
  \  in\n\
  \    region r limit 256 in\n\
  \      let val c = build (r, n) val d = build (r, i)\n\
  \          val k = ref 0\n\
  \          val g = (fn y => y + n) at r\n\
  \      in\n\
  \        while !k < 2 do (ref 1 at r; k := !k + 1);\n\
  \        g (Array.length a + Array.length z)\n\
  \        + (case c of Cons (x, _) => x | Nil => 0)\n\
  \        + (case d of Cons (x, _) => x | Nil => 0)\n\
  \      end\n\
  \    end + (if w = 0w3 then 1 else 0)\n\
  \    + (case if Array.sub (a, 2) > 0 then c1 else c2 of Cons (x, _) => x | Nil => 0)\n\
  \  end\n\
   fun main () = f 3\n"

(* Each site of [more_placements], checked by hand against the code part:
   the arrays' ALLOCNs go to the heap, the int array's and the unit
   array's length computed; the ref k has no site, being a value; the closure's
   ALLOCR to r's block, the one instruction both an allocation site and a
   closure site; the while loop's ALLOCR to r's block, the loop being
   compiled into f; mk's ALLOC in the two of its four copies whose object
   something reads, with the call's place beside mk's own; build's
   ALLOCR to the region passed to it, described by build's line and column
   and not by a region name the program never wrote.  Each object's bytes
   count its header word: a ref cell has one payload word, the closure of
   one capture one, and a constructor of two fields two. *)
let placement_report_names_no_invented_region () =
  Alcotest.(check string) "placement report"
    "     8  the heap: no region named, length computed ; p.sml:5:15 in f\n\
    \    17  the heap: no region named, length computed ; p.sml:6:15 in f\n\
    \    39  the heap: no region named, 12 bytes ; p.sml:3:27 in mk inlined at p.sml:7:24 in f\n\
    \    61  the heap: no region named, 12 bytes ; p.sml:3:27 in mk inlined at p.sml:7:69 in f\n\
    \    92  the region of the block at 10:5: named by the program, 8 bytes, closure of 1 capture \
     ; p.sml:13:20 in f\n\
    \   108  the region of the block at 10:5: named by the program, 8 bytes ; p.sml:15:26 in f\n\
    \   237  the region passed to the function at 2:5: named by the program, 12 bytes \
     ; p.sml:2:37 in build"
    (placement_part ~path:"p.sml" more_placements)

(* A source path with control characters reaches the report escaped, as
   every location does, that of the call a copy was made for included. *)
let placement_report_escapes_paths () =
  let path = "p\027[31m\n.sml" in
  let part = placement_part ~path more_placements in
  String.iter
    (fun c ->
      if (Char.code c < 0x20 && c <> '\n') || Char.code c > 0x7e then
        Alcotest.failf "an unescaped byte 0x%02x in %S" (Char.code c) part)
    part;
  Alcotest.(check bool) "lines as many as without" true
    (List.length (String.split_on_char '\n' part)
     = List.length
         (String.split_on_char '\n' (placement_part ~path:"p.sml" more_placements)))

let switch_stub =
  "datatype t = A of int | B of int\n\
   fun f (x : t) = case x of A n => (n + 1, x) | B m => f (A (m + m))\n\
   fun main () = let val (a, _) = f (A 2) val (b, _) = f (B 3) in a + b end\n"

(* The listing of [switch_stub].  The edge to A's case copies its payload
   word into n, since x lives on, so the JEQI at 30 lands on a stub of its
   own, after the blocks: the MOV and JMP at 71, which carry the switch's
   span (2:17), not that of the block written before them (2:54).  The
   calls of f in main are kept, or its loop would be copied for each. *)
let switch_stub_listing =
  "slots\n\
   fun main.0 : frame 6\n\
  \  block 0 ():\n\
  \    move 1 <- 0:u32.0\n\
  \    move 2 <- 2:int.0\n\
  \    let t.2@1 = A (2:int)\n\
  \    let t.3@1, t.4@2 = call f.1 (t.2) record 0 roots {}\n\
  \    move 3 <- 1:u32.0\n\
  \    move 4 <- 3:int.0\n\
  \    let t.5@3 = B (3:int)\n\
  \    let t.6@3, t.7@4 = call f.1 (t.5) record 2 roots {}\n\
  \    let t.8@1 = add@int t.3 t.6\n\
  \    return 1 x1\n\
   fun f.1 : frame 5\n\
  \  block 0 (x.9@0):\n\
  \    switch x.9\n\
  \  block 1 (n.10@2):\n\
  \    let t.11@2 = add@int n.10 1:int constant added\n\
  \    move 3 <- 0\n\
  \    move 4 <- 1\n\
  \    return 2 x3\n\
  \  block 2 (m.12@1):\n\
  \    let t.13@1 = add@int m.12 m.12\n\
  \    move 2 <- 0:u32.0\n\
  \    move 3 <- 1\n\
  \    let t.14@2 = A (t.13)\n\
  \    move 0 <- 2\n\
  \    move 1 <- 3\n\
  \    jump 0\n\
   code\n\
   function 0 main.0: entry 0, 30 bytes, last slot 5\n\
  \     0  01 01 00 00        LI r1,0                  ; p.sml:3:35 in main\n\
  \     4  01 02 02 00        LI r2,2                  ; p.sml:3:35 in main\n\
  \     8  20 00 01 00        CALL r0,1                ; p.sml:3:32 in main\n\
  \    12  01 03 01 00        LI r3,1                  ; p.sml:3:56 in main\n\
  \    16  01 04 03 00        LI r4,3                  ; p.sml:3:56 in main\n\
  \    20  20 02 01 00        CALL r2,1                ; p.sml:3:53 in main\n\
  \    24  11 01 03           ADDO r1,r3               ; p.sml:3:64 in main\n\
  \    27  22 01 01           RET r1,1                 ; p.sml:3:64 in main\n\
   function 1 f.1: entry 30, 47 bytes, last slot 4\n\
  \    30  b2 00 00 29 00     JEQI r0,0,+41            ; p.sml:2:17 in f\n\
  \    35  06 11 00           JMP +17                  ; p.sml:2:17 in f\n\
  \    38  b4 02 02 01 00     ADDOI r2,r2,1            ; p.sml:2:35 in f\n\
  \    43  02 03 00           MOV r3,r0                ; p.sml:2:35 in f\n\
  \    46  02 04 01           MOV r4,r1                ; p.sml:2:35 in f\n\
  \    49  22 02 03           RET r2,3                 ; p.sml:2:35 in f\n\
  \    52  11 01 01           ADDO r1,r1               ; p.sml:2:60 in f\n\
  \    55  01 02 00 00        LI r2,0                  ; p.sml:2:57 in f\n\
  \    59  02 03 01           MOV r3,r1                ; p.sml:2:57 in f\n\
  \    62  02 00 02           MOV r0,r2                ; p.sml:2:54 in f\n\
  \    65  02 01 03           MOV r1,r3                ; p.sml:2:54 in f\n\
  \    68  06 da ff           JMP -38                  ; p.sml:2:54 in f\n\
  \    71  02 02 01           MOV r2,r1                ; p.sml:2:17 in f\n\
  \    74  06 dc ff           JMP -36                  ; p.sml:2:17 in f\n\
   placement\n\
   message limit 64 bytes\n\
   size\n\
   function 0 main.0: 30 bytes\n\
   function 1 f.1: 47 bytes\n\
   duplicate function bytes: 0\n\
   code section: 77 bytes\n\
   function table: 2 words, 8 bytes\n\
   root-map table: 0 entries, 0 bytes\n\
   all three: 85 bytes\n\
   admission's working memory: 6 bytes\n\
   functions as code\n\
   datatype t.0 = t: A of int | B of int\n\
   function main.0 = main\n\
   function f.1 = f\n"

(* A switch edge that moves its case's payload into the target's
   parameters branches to a stub of its own after the function's blocks;
   the stub's code has the origin of the switch. *)
let listing_of_a_switch_stub () =
  let kept : Driver.options =
    { Driver.chosen with calls = Keep_calls; first_tests = Test_in_callee }
  in
  match Result.bind (Driver.program kept ~path:"p.sml" switch_stub) Driver.listing with
  | Ok listing -> Alcotest.(check string) "listing" (default_project ~heap:"89056" "stack_bytes = 32                 # derived: main.0 > f.1" ^ switch_stub_listing) listing
  | Error _ -> Alcotest.fail "no listing"

(* The deliberate fault: the image's FAULTs are FAULT 10,
   Unreachable, one for each application of [General.unreachable], and
   the origin of each, the source map a fault report reads, is the line
   of p.sml that applies it.  Fails when
   [General] wraps the primitive in a function, whose FAULT has the origin
   basis/general.sml. *)
let unreachable_faults_at_the_use () =
  let program =
    "fun pick (n : int) =\n\
    \  case n of\n\
    \    0 => 1\n\
    \  | 1 => General.unreachable ()\n\
    \  | _ => 2 + General.unreachable ()\n\
     fun count (n : int, k : int) = if k = 0 then pick n else count (n + 1, k - 1)\n\
     fun main () = count (0, 3)\n"
  in
  let outcome =
    run [ ("p.sml", program) ]
      [ "build"; "--listing"; "p.lst"; "p.sml"; "p.img" ]
  in
  check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
  match outcome.output with
  | Image { beside = [ listing ]; _ } ->
    (* Each code line's words from its mnemonic on, when it is FAULT. *)
    let fault_words line =
      let words =
        List.filter (( <> ) "") (String.split_on_char ' ' line)
      in
      let rec from = function
        | "FAULT" :: _ as rest -> Some (String.concat " " rest)
        | _ :: rest -> from rest
        | [] -> None
      in
      from words
    in
    Alcotest.(check (list string))
      "faults"
      [ "FAULT 10 ; p.sml:5:14 in pick"; "FAULT 10 ; p.sml:4:10 in pick" ]
      (List.filter_map fault_words
         (String.split_on_char '\n' listing.contents))
  | Image _ | Nothing | File _ | Files _ ->
    Alcotest.fail "no listing to write"

let verifier_answers () =
  check_outcome ~status:3 ~stdout:""
    ~stderr:
      "smlmc build: internal error: the verifier refused the image: \
       branch_target, function 1, pc 4\n"
    (Cli.verifier_refused "branch_target, function 1, pc 4");
  check_outcome ~status:2 ~stdout:"" ~stderr:"smlmc build: no answer\n"
    (Cli.no_verdict "no answer")

(* LI r0,3 and HALT r0. *)
let small_text = "LI r0,3\nHALT r0\n"

let small_code = "\x01\x00\x03\x00\x07\x00"

let asm_writes_the_code () =
  let read, last_limit = reader [ ("p.s", small_text) ] in
  let outcome = Cli.run ~read [ "asm"; "p.s"; "p.bin" ] in
  check_outcome ~status:0 ~stdout:"" ~stderr:"" outcome;
  Alcotest.(check (option int))
    "read limit"
    (Some Asm.max_source_bytes)
    !last_limit;
  match outcome.output with
  | Nothing | Image _ | Files _ -> Alcotest.fail "no file to write"
  | File file ->
    Alcotest.(check string) "path" "p.bin" file.path;
    Alcotest.(check string) "code" small_code file.contents

let asm_refuses_bad_text () =
  let outcome = run [ ("p.s", "LI r0,3\nFROB r1\n") ] [ "asm"; "p.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:
      "smlmc asm: line 2, column 1: expected a mnemonic of the instruction \
       table\n"
    outcome;
  check_no_write outcome

let asm_refuses_unreadable_source () =
  let outcome = run [] [ "asm"; "missing.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:"smlmc asm: cannot read the source: No such file or directory\n"
    outcome;
  check_no_write outcome

let asm_refuses_a_source_too_large () =
  let read ~path:_ ~limit:_ : Cli.input = Too_large in
  let outcome = Cli.run ~read [ "asm"; "big.s"; "o" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:
      (Printf.sprintf
         "smlmc asm: the source is larger than %d bytes\n"
         Asm.max_source_bytes)
    outcome;
  check_no_write outcome

let dis_prints_the_text () =
  let read, last_limit = reader [ ("p.bin", small_code) ] in
  let outcome = Cli.run ~read [ "dis"; "p.bin" ] in
  check_outcome ~status:0 ~stdout:small_text ~stderr:"" outcome;
  check_no_write outcome;
  Alcotest.(check (option int))
    "read limit"
    (Some Image.max_code_bytes)
    !last_limit

let dis_refuses_bad_code () =
  let outcome = run [ ("p.bin", "\x22\x05\x00") ] [ "dis"; "p.bin" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:"smlmc dis: unused_field_nonzero at PC 0\n"
    outcome

let dis_refuses_code_too_large () =
  let read ~path:_ ~limit:_ : Cli.input = Too_large in
  let outcome = Cli.run ~read [ "dis"; "big.bin" ] in
  check_outcome
    ~status:1
    ~stdout:""
    ~stderr:("smlmc dis: " ^ Dis.describe Code_section_size ^ "\n")
    outcome

let wrong_argument_counts_get_usage () =
  let usage_of args expected =
    check_outcome ~status:2 ~stdout:"" ~stderr:expected (run [] args)
  in
  usage_of [ "asm"; "p.s" ] "usage: smlmc asm SOURCE CODE\n";
  usage_of [ "asm"; "p.s"; "o"; "x" ] "usage: smlmc asm SOURCE CODE\n";
  usage_of [ "dis" ] "usage: smlmc dis CODE\n";
  usage_of [ "dis"; "a"; "b" ] "usage: smlmc dis CODE\n";
  let build_usage =
    "usage: smlmc build [--kinds KINDS]... [--listing LISTING] [--places PLACES] [--debug] \
     [MANIFEST] SOURCE IMAGE\n"
  in
  usage_of [ "build"; "p.sml" ] build_usage;
  usage_of [ "build"; "app.toml"; "p.sml"; "p.img"; "p.code" ] build_usage;
  usage_of [ "build"; "p.sml"; "p.img"; "--listing" ] build_usage;
  usage_of
    [ "build"; "--listing"; "a"; "p.sml"; "p.img"; "--listing"; "b" ]
    build_usage;
  usage_of [ "build"; "p.sml"; "p.img"; "--kinds" ] build_usage;
  usage_of [ "build"; "--lsting"; "a"; "p.sml"; "p.img" ] build_usage

let unknown_command_lists =
  QCheck2.Gen.(pair string_small (list_small string_small))

let unknown_answer_ignores_words =
  QCheck2.Test.make
    ~name:"the answer to an unknown command ignores its words"
    ~count:1000
    ~print:QCheck2.Print.(pair string (list string))
    unknown_command_lists
    (fun (word, rest) ->
      QCheck2.assume
        (not (List.exists (String.equal word) command_names));
      let read, last_limit = reader [] in
      let answer = Cli.run ~read (word :: rest) in
      let reference = run [] [ "" ] in
      Int.equal answer.status reference.status
      && String.equal answer.stderr reference.stderr
      && Option.is_none !last_limit)

(* Each finding of the locality check refuses the program with its one
   diagnostic, in full: at the operation that keeps the value, naming the
   value and its origin by line and column, and where to copy it.  The
   programs that use a region get the locality diagnostic, not the refusal
   of regions, which comes after the check.  A program whose `local` marks
   hold builds. *)
let locality_diagnostics () =
  let t =
    "datatype t = Leaf | Node of t * int\n\
     fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k\n"
  in
  let copy =
    "; build that value on the heap instead of in the region, or copy it to the \
     heap first"
  in
  let from_block line column =
    Printf.sprintf "which borrows from the region of the block at %d:%d" line column
  in
  List.iter
    (fun (name, expected, text) ->
      Alcotest.(check string) name expected (refusal (t ^ text)))
    [ ( "region of a while loop",
        "p.sml:6:24: this write stores the value at 6:30, which borrows from the region open \
         around the while at 6:7, in the mutable field of the value at 4:11" ^ copy,
        "fun main () =\n\
        \  let val c = ref Leaf val k = ref 0 in\n\
        \    region r limit 64 in\n\
        \      while !k < 2 do (c := (Node (Leaf, 4) at r); k := !k + 1)\n\
        \    end;\n\
        \    size (!c)\n\
        \  end" );
      ( "local in heap object",
        "p.sml:5:46: this heap object holds the value at 5:17, " ^ from_block 4 3
        ^ copy ^ ", or build this object in a region, as in `(x :: xs) at r`",
        "fun main () =\n\
        \  region r limit 64 in\n\
        \    let val n = Node (Leaf, 2) at r in size (Node (n, 3)) end\n\
        \  end" );
      ( "heap closure captures local",
        "p.sml:6:17: this closure, built on the heap, captures the value at 5:17, "
        ^ from_block 4 3 ^ copy,
        "fun main () =\n\
        \  region r limit 64 in\n\
        \    let val n = Node (Leaf, 2) at r\n\
        \        val g = fn (y : int) => size n + y\n\
        \    in g 1 end\n\
        \  end" );
      ( "closure retains local capture",
        "p.sml:7:20: this closure, built in a region, captures the value at 6:19, "
        ^ from_block 5 5 ^ ", and its code keeps what the closure captures" ^ copy,
        "fun main () =\n\
        \  let val c = ref Leaf in\n\
        \    region r limit 64 in\n\
        \      let val n = Node (Leaf, 2) at r\n\
        \          val g = (fn (y : int) => (c := n; y)) at r\n\
        \      in g 3 end\n\
        \    end\n\
        \  end" );
      ( "local argument retained",
        "p.sml:5:30: this call passes the value at 5:36, " ^ from_block 5 3
        ^ ", to a parameter that the function it calls keeps or that its type leaves \
           unmarked" ^ copy,
        "fun wrap (n : t) = Node (n, 0)\n\
         fun main () =\n\
        \  region r limit 64 in size (wrap (Node (Leaf, 2) at r)) end" );
      ( "local in mutable field",
        "p.sml:5:36: this write stores the value at 5:42, " ^ from_block 5 15
        ^ ", in the mutable field of the value at 4:15" ^ copy,
        "fun main () =\n\
        \  let val c = ref Leaf\n\
        \      val _ = region r limit 64 in c := (Node (Leaf, 4) at r) end\n\
        \  in size (!c) end" );
      ( "a region parameter as the origin",
        "p.sml:3:36: this write stores the value at 3:42, which borrows from the \
         region passed to the function at 3:5, in the mutable field of the value \
         at 3:23" ^ copy,
        "fun keep (r : region, c : t ref) = c := (Node (Leaf, 1) at r)\n\
         fun main () =\n\
        \  let val c = ref Leaf in region r limit 64 in keep (r, c) end; size (!c) end" );
      ( "block result borrows block",
        "p.sml:4:17: the result of this region block, the value at 4:38, borrows \
         from the block's own region; copy that value to the heap, or to a region \
         that encloses the block, before the block ends",
        "fun main () =\n\
        \  let val own = region r limit 64 in Node (Leaf, 3) at r end\n\
        \  in size own end" );
      (* The marked result of a primitive, as its type states it: the
         vector the builder freezes borrows from the array of zeros, which
         lives in the region passed. *)
      ( "primitive result borrows block",
        "p.sml:4:15: the result of this region block, the value at 4:37, borrows \
         from the block's own region; copy that value to the heap, or to a region \
         that encloses the block, before the block ends",
        "fun main () =\n\
        \  let val v = region r limit 256 in Vector.tabulateIn (r, 3, fn i => i) end\n\
        \  in Vector.length v end" );
      ( "fn use retains local param",
        "p.sml:4:7: this function keeps its parameter at 4:19, which the signature \
         it is used through marks `local`; copy that parameter to the heap before \
         keeping it",
        "structure Stash :> sig val keep : t ref * local t -> int end = struct\n\
        \  fun keep (cell, x) = (cell := x; 0)\n\
         end\n\
         fun main () = Stash.keep (ref Leaf, Node (Leaf, 2))" );
      ( "fn use result borrows",
        "p.sml:4:22: this function's result at 4:25 can borrow from a `local` \
         parameter, a region it is passed or what its closure captures, but the \
         type it is used at leaves that result unmarked; copy the result to the \
         heap before returning it",
        "fun apply (f : local t -> t, n : local t) = size (f n)\n\
         fun main () = apply (fn x => x, Node (Leaf, 2))" );
      ( "region never left",
        "p.sml:5:26: this call is the last thing the region block at 4:3 does and \
         leads back to the function at 3:5, so each turn opens one more region and \
         leaves none; end the block, then call",
        "fun drain n =\n\
        \  region r limit 64 in\n\
        \    if n = 0 then 0 else drain (n - 1)\n\
        \  end\n\
         fun main () = drain 3" ) ];
  List.iter
    (fun (name, text) ->
      match Driver.program Driver.chosen ~path:"p.sml" (t ^ text) with
      | Ok _ -> ()
      | Error _ -> Alcotest.failf "the driver refused %s, whose `local` marks hold" name)
    [ ( "a local parameter",
        "fun first (n : local t) = size n\nfun main () = first (Node (Leaf, 2))" );
      (* The primitives on refs, arrays and vectors take the object at a
         parameter their type marks `local`, so they apply to objects in
         a region. *)
      ( "primitives on region objects",
        "fun main () =\n\
        \  region r limit 512 in\n\
        \    let val a = Array.newIn (r, 4, 0)\n\
        \        val c = ref 7 at r\n\
        \        val v = Vector.tabulateIn (r, 3, fn i => i * 2)\n\
        \    in\n\
        \      Array.update (a, 1, !c);\n\
        \      Array.sub (a, 1) + Array.length a + Vector.sub (v, 2) + Vector.length v\n\
        \      + List.foldl (op +) 0 (List.map (fn x => !x) [ref 1])\n\
        \    end\n\
        \  end" ) ]

(* A writer cannot be copied out of the call it is lent for, so what is
   said of one kept is to use it there. *)
let kept_writers () =
  let lending =
    "fun lent () : Buffer.writer = lent ()\n\
     fun lend (f : (local Buffer.writer) -> int) = f (lent ())\n"
  in
  let use =
    "a writer works only until the function it is lent to returns: append to it inside \
     that function, and keep the values to append, not the writer"
  in
  List.iter
    (fun (name, expected, text) ->
      Alcotest.(check string) name expected (refusal (lending ^ text)))
    [ ( "in a ref",
        "p.sml:4:13: this write stores the value at 4:21, which borrows from the writer \
         lent to the parameter at 4:7, in the mutable field of the value at 3:23; " ^ use,
        "fun main () = let val kept = ref NONE in lend\n\
        \  (fn w => (kept := SOME w; 0)) end" );
      ( "in a ref, from an option",
        "p.sml:3:59: this write stores the `local` parameter at 3:11, in the mutable field \
         of the value at 3:59; " ^ use,
        "fun keep (w : local (Buffer.writer option)) = let val _ = ref w in 0 end\n\
         fun main () = lend (fn w => keep (SOME w))" );
      ( "by a function whose type does not mark it",
        "p.sml:4:12: this call passes the writer lent to the parameter at 4:7, to a \
         parameter that the function it calls keeps or that its type leaves unmarked; "
        ^ use ^ "; a function type that takes one marks it, as in `(local Buffer.writer) -> int`",
        "fun main () = let fun by (f : Buffer.writer -> int) = lend\n\
        \  (fn w => f w) in by (fn _ => 0) end" );
      ( "by a function behind a signature",
        "p.sml:5:14: this function keeps its parameter at 5:20, which the signature it is used \
         through marks `local`; " ^ use,
        "structure S :> sig type t val up : local Buffer.writer -> local t val keep : local t -> int end =\n\
        \ struct type t = Buffer.writer fun up (w : local t) = w\n\
        \         fun keep (w : t) = let val _ = ref w in 0 end end\n\
         fun main () = lend (fn w => S.keep (S.up w))" );
      ( "by a closure on the heap",
        "p.sml:4:40: this closure, built on the heap, captures the writer lent to the \
         parameter at 4:24; a writer works only until the function it is lent to returns, \
         and a closure on the heap can outlive it: build the closure in a region, as in \
         `(fn n => put (w, n)) at r`",
        "fun put (w : Buffer.writer, n : int) = case Buffer.buildInto (w, <<n:i32>>) of _ => ()\n\
         fun main () = lend (fn w => (List.app (fn n => put (w, n)) [1, 2]; 0))" );
      ( "in a list on the heap",
        "p.sml:3:41: this heap object holds the writer lent to the parameter at 3:24; a \
         writer works only until the function it is lent to returns, and a value on the heap \
         can outlive it: build the value in a region, as in `(w :: nil) at r`",
        "fun main () = lend (fn w => List.length [w])" );
      ( "by a function that keeps it",
        "p.sml:4:29: this call passes the writer lent to the parameter at 4:24, to a \
         parameter that the function it calls keeps or that its type leaves unmarked; " ^ use,
        "fun keep (w : Buffer.writer) = let val _ = ref w in 0 end\n\
         fun main () = lend (fn w => keep w)" );
      (* A diagnostic asks whether the value kept holds a writer, and reads
         each of these datatypes once to say no. *)
      ( "datatypes that each hold all the others, and no writer",
        "p.sml:4:39: this write stores the `local` parameter at 4:11, in the mutable field of \
         the value at 4:39; copy that value to the heap first, or leave the `local` mark off \
         the parameter at 4:11",
        let count = 20 in
        let all make = String.concat " " (List.init count make) in
        let constructors i =
          Printf.sprintf "%s t%d = E%d%s"
            (if i = 0 then "datatype" else "and")
            i i
            (all (fun j -> Printf.sprintf "| C%d_%d of t%d" i j j))
        in
        all constructors
        ^ "\nfun keep (x : local t0) = let val _ = ref x in 0 end\nfun main () = keep E0" );
      ( "as a result",
        "p.sml:4:33: this function's result at 4:36 can borrow from a `local` parameter, a \
         region it is passed or what its closure captures, but the type it is used at leaves \
         that result unmarked; " ^ use,
        "fun back (f : (local Buffer.writer) -> Buffer.writer) = f (lent ())\n\
         fun main () = let val _ = back (fn w => w) in 0 end" );
      ( "in a message",
        "p.sml:3:69: a value of type writer cannot be a message: it holds a writer, which \
         only the process that has it can use; instantiation path: main.0 -> send.2 (used at \
         p.sml:5:41)",
        "fun send (p : Buffer.writer Process.pid, w : local Buffer.writer) = Process.send (p, w)\n\
         fun address () : Buffer.writer Process.pid = address ()\n\
         fun main () = lend (fn w => let val _ = send (address (), w) in 0 end)" )
    ]

(* A known function or a primitive used as a value takes the marks of
   the type expected of it, and the [fn] built for the use is held to
   that type by its summary, while the call inside keeps the callee's
   own contract: its summary, a primitive's marks, or a sealed name's
   specification. *)
let known_function_values () =
  List.iter
    (fun (name, expected, text) ->
      Alcotest.(check string) name expected (refusal text))
    [ ( "retaining function at a local parameter",
        "p.sml:6:20: this call passes the `local` parameter at 6:20, to a \
         parameter that the function it calls keeps or that its type leaves \
         unmarked; copy that value to the heap first, or leave the `local` mark \
         off the parameter at 6:20",
        "fun keep (cell : int array ref, a : int array) = cell := a\n\
         fun each (f : int array ref * local int array -> unit) =\n\
        \  let val cell = ref (Array.fromList [0]) in\n\
        \    f (cell, Array.fromList [1]); Array.length (!cell)\n\
        \  end\n\
         fun main () = each keep" );
      ( "identity at an unmarked result",
        "p.sml:3:35: this function's result at 3:35 can borrow from a `local` \
         parameter, a region it is passed or what its closure captures, but the \
         type it is used at leaves that result unmarked; copy the result to the \
         heap before returning it",
        "fun id a = a\n\
         fun apply (f : local int array -> int array) = f (Array.fromList [1])\n\
         fun main () = Array.length (apply id)" );
      ( "region allocator at a global result",
        "p.sml:3:19: this function's result at 3:19 can borrow from a `local` \
         parameter, a region it is passed or what its closure captures, but the \
         type it is used at leaves that result unmarked; copy the result to the \
         heap before returning it",
        "fun use (f : region * int * int -> int array) =\n\
        \  region r limit 64 in Array.length (f (r, 2, 0)) end\n\
         fun main () = use Array.newIn" );
      (* The contract of a sealed name is its specification, whatever
         the body does: [len] keeps nothing, but its specification
         leaves the parameter unmarked. *)
      ( "sealed function at a local parameter",
        "p.sml:4:20: this call passes the `local` parameter at 4:20, to a \
         parameter that the function it calls keeps or that its type leaves \
         unmarked; copy that value to the heap first, or leave the `local` mark \
         off the parameter at 4:20",
        "structure S :> sig val len : int array -> int end =\n\
        \  struct fun len a = Array.length a end\n\
         fun each (f : local int array -> int) = f (Array.fromList [1])\n\
         fun main () = each S.len" ) ];
  List.iter
    (fun (name, text) -> builds name text)
    [ ( "primitives as unmarked functions",
        "fun main () =\n\
        \  List.foldl (op +) 0 (List.map ! [ref 1, ref 2])\n\
        \  + List.foldl (op +) 0\n\
        \      (List.map Array.length [Array.fromList [1], Array.fromList [2, 3]])" );
      ( "a local-marked function as an unmarked one",
        "fun len (a : local int array) = Array.length a\n\
         fun bump (c : local int ref) = c := !c + 1\n\
         fun main () =\n\
        \  let val cells = [ref 1, ref 2] in\n\
        \    List.app bump cells;\n\
        \    List.foldl (op +) 0 (List.map len [Array.fromList [1], Array.fromList [2, 3]])\n\
        \  end" );
      (* The client sees one arrow of [f], which takes two: the spine
         ends at the abstract result. *)
      ( "a curried sealed function with an abstract result",
        "structure S :> sig type t val f : int -> t val app : t -> int -> int end =\n\
        \  struct type t = int -> int fun f x y = x + y fun app g n = g n end\n\
         fun main () = S.app (S.f 1) 2" );
      ( "an alias of a primitive",
        "val deref = !\n\
         fun main () = List.foldl (op +) 0 (List.map deref [ref 1, ref 2])" );
      (* With nothing fixing its marks, an alias inside a function takes
         [len]'s own, so it still takes a local argument. *)
      ( "an alias keeps the declared marks",
        "fun len (a : local int array) = Array.length a\n\
         fun count (a : local int array) = let val h = len in h a end\n\
         fun main () = region r limit 64 in count (Array.newIn (r, 2, 0)) end" ) ]

(* A builder compiled as Basis code is checked through its body under
   every name: through a top-level alias, a structure that renames
   [Vector], a binding in a structure, a [val] inside a function and a
   value passed to a function (the public name itself, applied directly, is
   covered by the locality agreement run).  A list of integers in a region is accepted, as
   the body retains nothing at [int], which the primitive's unmarked
   parameter would refuse; a list holding a [local] vector is refused, as
   the body's element write retains it, which a [local] mark on the
   primitive's parameter would hide.  Applied where it is named, the
   application is refused; used as a value, the function built for the
   use, held to its [local] parameter. *)
let builder_under_every_name () =
  let bytes_list = "type bytes = u8 vector\n" in
  let applied (decl, name) =
    ( bytes_list ^ decl
      ^ "fun f (frame : local bytes) =\n\
        \  region r limit 64 in Vector.length (" ^ name ^ " ((frame :: []) at r)) end\n\
         fun main () = f (Vector.fromList [0w1 : u8])",
      decl
      ^ "fun f () = region r limit 64 in Vector.length (" ^ name ^ " ((1 :: []) at r)) end\n\
         fun main () = f ()" )
  in
  (* The application at 4:39, its list at 4:[column]. *)
  let retained column =
    Printf.sprintf
      "p.sml:4:39: this call passes the value at 4:%d, which borrows from the \
       `local` parameter at 3:8, to a parameter that the function it calls keeps \
       or that its type leaves unmarked; copy that value to the heap first, or \
       leave the `local` mark off the parameter at 3:8\n\
       p.sml:4:39: this call passes the value at 4:%d, which borrows from the \
       region of the block at 4:3, to a parameter that the function it calls \
       keeps or that its type leaves unmarked; build that value on the heap \
       instead of in the region, or copy it to the heap first"
      column column
  in
  (* The function built for the use at [line]:[column]. *)
  let held line column =
    Printf.sprintf
      "p.sml:%d:%d: this call passes the `local` parameter at %d:%d, to a \
       parameter that the function it calls keeps or that its type leaves \
       unmarked; copy that value to the heap first, or leave the `local` mark \
       off the parameter at %d:%d"
      line column line column line column
  in
  let forms =
    [ ("a top-level alias", applied ("val make = Vector.fromList\n", "make"), retained 46);
      ( "a structure renaming Vector",
        applied ("structure V = Vector\n", "V.fromList"),
        retained 52 );
      ( "a binding in a structure",
        applied ("structure Build = struct val vector = Vector.fromList end\n", "Build.vector"),
        retained 54 );
      ( "a val inside a function",
        ( bytes_list
          ^ "fun f (frame : local bytes) =\n\
            \  let val h : local bytes list -> bytes vector = Vector.fromList\n\
            \  in region r limit 64 in Vector.length (h ((frame :: []) at r)) end end\n\
             fun main () = f (Vector.fromList [0w1 : u8])",
          "fun f () =\n\
          \  let val h : local int list -> int vector = Vector.fromList\n\
          \  in region r limit 64 in Vector.length (h ((1 :: []) at r)) end end\n\
           fun main () = f ()" ),
        held 3 50 );
      ( "a value passed to a function",
        ( bytes_list
          ^ "fun apply (f : local bytes list -> bytes vector, xs : local bytes list) = f xs\n\
             fun g (frame : local bytes) =\n\
            \  region r limit 64 in\n\
            \    Vector.length (apply (Vector.fromList, (frame :: []) at r))\n\
            \  end\n\
             fun main () = g (Vector.fromList [0w1 : u8])",
          "fun apply (f : local int list -> int vector, xs : local int list) = f xs\n\
           fun g () =\n\
          \  region r limit 64 in Vector.length (apply (Vector.fromList, (1 :: []) at r)) end\n\
           fun main () = g ()" ),
        held 5 27 ) ]
  in
  List.iter
    (fun (name, (refused, accepted), expected) ->
      Alcotest.(check string) name expected (refusal refused);
      builds name accepted)
    forms

(* An effect verdict does not depend on arity raising: main's full
   application of the curried add calls add and applies the closure add's
   fn builds, so main is refused with the same path whether or not the
   arity of add is raised, which compiles the call with no closure, and
   whatever calls through values are made direct.
   Declaring both arguments makes the full application one call that
   builds nothing, accepted both ways. *)
let effect_verdict_and_arity () =
  let curried = "fun add (a : int) = fn (b : int) => a + b\n@noheap fun main () = add 1 2\n" in
  let declared = "fun add (a : int) (b : int) = a + b\n@noheap fun main () = add 1 2\n" in
  List.iter
    (fun (name, options) ->
      (match Driver.program options ~path:"p.sml" curried with
      | Error (Refused lines) ->
          Alcotest.(check (list string))
            name
            [
              "p.sml:2:1: main is annotated @noheap, but main -> add -> a closure of fn allocates on \
               the heap at p.sml:1:21; allocate it in a region, as in `(x :: xs) at r`, or leave @noheap off \
               the function";
            ]
            lines
      | Error (Internal text) -> Alcotest.fail ("internal: " ^ text)
      | Ok _ -> Alcotest.fail (name ^ ": main's closure passed"));
      match Driver.program options ~path:"p.sml" declared with
      | Ok _ -> ()
      | Error (Refused lines) -> Alcotest.fail (name ^ ": " ^ String.concat "; " lines)
      | Error (Internal text) -> Alcotest.fail ("internal: " ^ text))
    [
      ("arity raised", Driver.chosen);
      ("arity kept", { Driver.chosen with arity = Keep_arity });
      ("known names only", { Driver.chosen with value_calls = Known_names });
    ]

let () =
  Alcotest.run
    "smlmc"
    [ ( "cli",
        [ Alcotest.test_case "stub names its item" `Quick stub_names_its_item;
          Alcotest.test_case "an app states its class" `Quick app_states_its_class;
          Alcotest.test_case "an app states its message limit" `Quick app_states_its_message_limit;
          Alcotest.test_case "an app states its classes" `Quick app_states_its_classes;
          Alcotest.test_case "an app states its registrations" `Quick app_states_its_registrations;
          Alcotest.test_case "an app states its restarts" `Quick app_states_its_restarts;
          Alcotest.test_case "registrations told apart" `Quick registrations_told_apart;
          Alcotest.test_case "manifests refused" `Quick manifests_refused;
          Alcotest.test_case "any manifest is answered" `Quick any_manifest_answered;
          Alcotest.test_case "the kinds of a product" `Quick kinds_judged;
          Alcotest.test_case "the C of kinds" `Quick kinds_written;
          Alcotest.test_case "region limits" `Quick region_limits;
          Alcotest.test_case "region programs pass lowering" `Quick
            region_programs_pass_lowering;
          Alcotest.test_case "locality diagnostics" `Quick locality_diagnostics;
          Alcotest.test_case "kept writers" `Quick kept_writers;
          Alcotest.test_case "known function values" `Quick known_function_values;
          Alcotest.test_case "effect verdict and arity" `Quick effect_verdict_and_arity;
          Alcotest.test_case "a builder under every name" `Quick builder_under_every_name;
          Alcotest.test_case "build writes the image" `Quick build_writes_the_image;
          Alcotest.test_case
            "build computes top-level values"
            `Quick
            build_computes_top_level_values;
          Alcotest.test_case "build hands over kinds" `Quick build_hands_over_kinds;
          Alcotest.test_case "build refuses inputs" `Quick build_refuses_inputs;
          Alcotest.test_case "build writes a listing" `Quick build_writes_a_listing;
          Alcotest.test_case "build writes the places of the project file" `Quick
            build_writes_the_places;
          Alcotest.test_case "listing of a switch stub" `Quick
            listing_of_a_switch_stub;
          Alcotest.test_case "unreachable faults at the use" `Quick
            unreachable_faults_at_the_use;
          Alcotest.test_case "the verifier's answers" `Quick verifier_answers;
          Alcotest.test_case "asm writes the code" `Quick asm_writes_the_code;
          Alcotest.test_case "asm refuses bad text" `Quick asm_refuses_bad_text;
          Alcotest.test_case
            "asm refuses an unreadable source"
            `Quick
            asm_refuses_unreadable_source;
          Alcotest.test_case
            "asm refuses a source too large"
            `Quick
            asm_refuses_a_source_too_large;
          Alcotest.test_case "the placement report" `Quick placement_report;
          Alcotest.test_case "the placement report names no invented region" `Quick
            placement_report_names_no_invented_region;
          Alcotest.test_case
            "the placement report escapes paths"
            `Quick
            placement_report_escapes_paths;
          Alcotest.test_case "dis prints the text" `Quick dis_prints_the_text;
          Alcotest.test_case "dis refuses bad code" `Quick dis_refuses_bad_code;
          Alcotest.test_case
            "dis refuses code too large"
            `Quick
            dis_refuses_code_too_large;
          Alcotest.test_case
            "wrong argument counts get the usage"
            `Quick
            wrong_argument_counts_get_usage;
          QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 3 |])
            unknown_answer_ignores_words ] );
      ( "build refuses",
        List.map
          (fun (name, text, diagnostic) ->
            Alcotest.test_case name `Quick (build_refuses text diagnostic))
          refusals
        @ [ Alcotest.test_case "every match refusal" `Quick
              every_match_refusal ] ) ]
