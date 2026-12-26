(* What a program can write with the structures of the kinds of device, and what
   it is refused: each program is an app of one process, built as smlmc builds
   one, with the kinds of App_fixture. *)

(* The project file of an app of one class, whose [devices] table is [lines]. *)
let manifest lines =
  let text =
    "[app]\nmax_message_bytes = 48\n[[process]]\nname = \"p\"\nentry = \"main\"\nstart = 1\n\
     stack_bytes = 1024\nheap_space_bytes = 2048\nscratch_bytes = 1024\nmailbox_bytes = 128\n\
     registrations = 1\non_fault = \"stop\"\n[devices]\n" ^ lines
  in
  match Manifest.read ~path:"p.toml" text with
  | Ok manifest -> manifest
  | Error reason -> failwith reason

(* A line for each device that the entry of [body] takes, as [entry] writes it. *)
let lines_of body =
  let device = Str.regexp "[{,] ?\\([a-z0-9]+\\) : \\(Pin.output\\|Probe.device\\)" in
  let rec from at =
    match Str.search_forward device body at with
    | exception Not_found -> ""
    | (_ : int) ->
      let field = Str.matched_group 1 body in
      let next = Str.match_end () in
      Printf.sprintf "%s = \"%s\"\n" field field ^ from next
  in
  from 0

let app ?(start = 1) ~lines body =
  let ({ classes; _ } : Manifest.t) as manifest = manifest lines in
  let started (stated : Manifest.process_class) = { stated with start; slots = start } in
  Driver.app Driver.chosen ~kinds:App_fixture.kinds
    ~manifest:{ manifest with classes = List.map started classes }
    ~path:"p.sml"
    ("datatype msg = M\n" ^ body)

let built ?start body = app ?start ~lines:(lines_of body) body

let admitted body () =
  match built body with
  | Ok _ -> ()
  | Error (Refused texts) -> Alcotest.failf "refused: %s" (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.failf "internal error: %s" text

let refused ?start body reason () =
  let holds text =
    match Str.search_forward (Str.regexp_string reason) text 0 with
    | (_ : int) -> true
    | exception Not_found -> false
  in
  match built ?start body with
  | Ok _ -> Alcotest.fail "admitted"
  | Error (Refused texts) when List.exists holds texts -> ()
  | Error (Refused texts) -> Alcotest.failf "refused for another reason: %s" (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.failf "internal error: %s" text

let entry parameters body = Printf.sprintf "fun main (%s, self : msg Process.mailbox) : unit = %s" parameters body
let with_probe = entry "{d : Probe.device}"

let no_scope operation =
  Printf.sprintf
    "Probe.device.%s is not compiled yet: the compiler makes no code for an operation whose \
     driver lends memory to a callback"
    operation

let waits operation path =
  Printf.sprintf "may be the callback of Probe.device.%s, which must not wait, but %s" operation path

let thirteen =
  "{" ^ String.concat ", " (List.init 13 (Printf.sprintf "d%d : Pin.output")) ^ "}"

let admits =
  [ ("a pin set by its entry", entry "{led : Pin.output}" "Pin.set (led, true)");
    ( "one operation of each answer",
      with_probe
        "( Probe.drop d; ignore (Probe.wide (d, 0w1)); ignore (Probe.ready d)\n\
         ; case Probe.read (d, 0w1, true) of\n\
         Ok _ => () | Err Probe.Read.Busy => () | Err (Probe.Read.Lost _) => () )" );
    ( "a function of a device of any kind",
      "fun same (d : 'k Process.device) = d\n"
      ^ entry "{d : Probe.device, led : Pin.output}"
          "(Probe.drop (same d); Pin.set (same led, true))" );
    ( "the watches of two devices of two kinds with one message",
      entry "{d : Probe.device, led : Pin.output}"
        "( Process.watch (d, self, M); Process.watch (led, self, M)\n\
         ; case Process.receive self of M => Pin.set (led, true) )" );
    ( "a watch set by a function that takes a device of any kind",
      "fun told (device, self) = Process.watch (device, self, M)\n"
      ^ entry "{d : Probe.device, led : Pin.output}"
          "(Process.cancel (told (d, self)); ignore (told (led, self)))" );
    ("an empty list of devices at top level", "val none : Pin.output list = []\n" ^ with_probe "()");
    ("no devices", entry "()" "()");
    ("an operation named as a function of the Basis", with_probe "Probe.stringEqual d") ]

let refusals =
  [ ( "a take",
      with_probe "ignore (Probe.take (d, fn read => Bytes.length read))",
      no_scope "take" );
    ( "a prefix",
      with_probe "ignore (Probe.part (d, fn read => Bytes.length read))",
      no_scope "part" );
    ( "a fill",
      with_probe
        "case Probe.send (d, 0w1, fn w => Buffer.buildInto (w, <<1:u8>>)) of\n\
         Ok () => () | Err Probe.Send.Busy => () | Err (Probe.Send.Callback _) => ()",
      no_scope "send" );
    ( "a prefix whose callback counts nothing",
      with_probe "ignore (Probe.part (d, fn _ => ()))",
      "type mismatch" );
    ( "a watch of something that is no device",
      with_probe "ignore (Process.watch (3, self, M))",
      "expected 'a device * 'b mailbox * 'b, found int * msg mailbox * msg" );
    ( "a watch with a message of another type",
      with_probe "ignore (Process.watch (d, self, \"M\"))",
      "expected Probe.device * msg mailbox * msg, found Probe.device * msg mailbox * string" );
    ( "a device of another kind",
      with_probe "Pin.set (d, true)",
      "expected Pin.output * bool, found Probe.device * bool" );
    ("a number for a device", with_probe "Pin.set (3, true)", "expected Pin.output * bool, found int * bool");
    ( "another operation's case",
      with_probe "case Probe.read (d, 0w1, true) of Err Probe.Take.Empty => () | _ => ()",
      "type mismatch in the patterns of a match" );
    ( "a device in a message",
      "fun main ({d : Probe.device}, self : Probe.device Process.mailbox) : unit = \
       ignore (Process.send (Process.self self, d))",
      "it holds a device, which only the process that holds it uses" );
    ("two devices compared", entry "{d : Probe.device, e : Probe.device}" "if d = e then () else ()",
      "`=` does not apply to devices" );
    ("a device of no kind", entry "{d : int Process.device}" "()", "has type {d : int device}");
    ("a field that is no device", entry "{d : Probe.device, n : int}" "()", "expected unit * t mailbox");
    ("a kind left open", entry "{d : 'k Process.device}" "()", "polymorphic type");
    ("more devices than a process has", entry thirteen "()", "takes 13 devices, and a process has at most 12");
    ( "a callback that receives",
      with_probe "ignore (Probe.take (d, fn _ => case Process.receive self of M => 1))",
      waits "take" "fn -> a receive waits at p.sml:2:" );
    ( "a callback that receives until a deadline",
      with_probe
        "ignore (Probe.take (d, fn _ => case Process.receiveBy (self, Time.deadline \
         (Time.fromSeconds 1)) of SOME M => 1 | NONE => 2))",
      waits "take" "fn -> receiveBy -> a receive waits at " );
    ( "a callback that sleeps",
      with_probe
        "ignore (Probe.send (d, 0w1, fn w => (Process.sleep (Time.fromSeconds 1); \
         Buffer.buildInto (w, <<1:u8>>))))",
      waits "send" "fn -> sleep -> a sleep waits at " );
    ( "a callback that waits in a function it calls",
      "fun next self = case Process.receive self of M => 1\n\
       fun count (input, self) = Bytes.length input + next self\n"
      ^ with_probe "ignore (Probe.part (d, fn input => count (input, self)))",
      waits "part" "fn -> count -> next -> a receive waits at p.sml:2:" );
    ( "a function that waits, named as the callback",
      "fun pause (_ : local bytes) = (Process.sleep (Time.fromSeconds 1); 1)\n"
      ^ with_probe "ignore (Probe.part (d, pause))",
      waits "part" "pause -> pause -> sleep -> a sleep waits at " );
    ( "a callback given by the caller of the function that takes",
      "fun count (d, f) = ignore (Probe.part (d, f))\n"
      ^ with_probe
          "(count (d, fn _ => 1); count (d, fn _ => (Process.sleep (Time.fromSeconds 1); 1)))",
      waits "part" "fn -> sleep -> a sleep waits at " );
    ( "a callback out of a ref",
      with_probe
        "let val kept = ref (fn (_ : local bytes) => (Process.sleep (Time.fromSeconds 1); 1))\n\
         in ignore (Probe.part (d, !kept)) end",
      waits "part" "fn -> sleep -> a sleep waits at " );
    ( "a callback that a function returns",
      "fun chosen () = fn (_ : local bytes) => (Process.sleep (Time.fromSeconds 1); 1)\n"
      ^ with_probe "ignore (Probe.part (d, chosen ()))",
      waits "part" "fn -> sleep -> a sleep waits at " );
    ( "a function of the callback's type that no operation is given",
      "fun pause (_ : local bytes) = (Process.sleep (Time.fromSeconds 1); 1)\n\
       fun run (f : local bytes -> int) = f (Bytes.buildHeap <<1:u8>>)\n"
      ^ with_probe "(ignore (run pause); ignore (Probe.part (d, fn _ => 1)))",
      no_scope "part" );
    ( "a wait before the operation and after it",
      with_probe
        "(ignore (Process.receive self); ignore (Probe.take (d, fn _ => 1)); \
         Process.sleep (Time.fromSeconds 1))",
      no_scope "take" );
    ( "a scoped call in a function that allocates nothing",
      "@noalloc\nfun f d = ignore (Probe.take (d, fn _ => 1))\n" ^ with_probe "f d",
      "the scoped call Probe.device.take allocates in a region" );
    ( "a kind that no class is handed",
      "fun f (p, on) = Pin.set (p, on)\n" ^ with_probe "List.app (fn p => f (p, true)) []",
      "Pin.output.set can never run: no process class of the app is handed a device" ) ]

(* A function that takes a function, in the ways one can call what it is given,
   as its declarations and a call of it that gives it [f]. *)
type way = { way : string; declares : string; gives : string -> string; path : string }

let once = "fun once (f, n : int) : int = f n\n"

(* What each calls is read from the program. *)
let followed =
  [ { way = "passed to a loop of the Basis";
      declares = "";
      gives = Printf.sprintf "(List.app (fn n => ignore ((%s) n)) [1, 2]; 1)";
      path = "app -> loop -> fn" };
    { way = "called"; declares = once; gives = Printf.sprintf "once (%s, 1)"; path = "once" };
    { way = "passed on";
      declares = once ^ "fun twice (f, n) = once (f, once (f, n))\n";
      gives = Printf.sprintf "twice (%s, 1)";
      path = "twice -> once" };
    { way = "passed round a recursion";
      declares =
        "fun even (f, n) : int = if n = 0 then f 0 else odd (f, n - 1)\n\
         and odd (f, n) = if n = 0 then 0 else even (f, n - 1)\n";
      gives = Printf.sprintf "odd (%s, 3)";
      path = "odd -> even" };
    { way = "in a record";
      declares = "fun run {code : int -> int, on} = code on\n";
      gives = Printf.sprintf "run {code = %s, on = 1}";
      path = "run" };
    { way = "in a closure that is passed";
      declares = once ^ "fun wrapped f = once (fn n => f (n + 1), 1)\n";
      gives = Printf.sprintf "wrapped (%s)";
      path = "wrapped -> once -> fn" };
    { way = "passed on by a closure";
      declares = once ^ "fun within f = let val g = fn n => once (f, n) in g 1 end\n";
      gives = Printf.sprintf "within (%s)";
      path = "within -> g -> once" };
    { way = "chosen by a case";
      declares = once ^ "fun chosen (f, n) = once (case n of 0 => (fn n => n) | _ => f, n)\n";
      gives = Printf.sprintf "chosen (%s, 1)";
      path = "chosen -> once" };
    { way = "given to a function value";
      declares = once ^ "fun through g = g (fn n => n) : int\n";
      gives = (fun f -> Printf.sprintf "(fn g => once (g, 1)) (%s)" f);
      path = "fn -> once" };
    { way = "given to a function of unknown origin";
      declares = "fun stored f = let val cell = ref (fn g => g 1 : int) in (!cell) f end\n";
      gives = Printf.sprintf "stored (%s)";
      path = "stored -> fn" } ]

(* Where one comes from is not followed: any function of its type counts. *)
let of_unknown_origin =
  [ { way = "kept in a ref";
      declares = "fun kept f = let val cell = ref f in (!cell) 1 : int end\n";
      gives = Printf.sprintf "kept (%s)";
      path = "kept" };
    { way = "returned";
      declares = "fun same (f : int -> int) = f\n";
      gives = Printf.sprintf "same (%s) 1";
      path = "" };
    { way = "in a datatype";
      declares = "datatype box = Empty | Box of int -> int\n\
                  fun unboxed (Box f) = f 1 | unboxed Empty = 0\n";
      gives = Printf.sprintf "unboxed (Box (%s))";
      path = "unboxed" } ]

let calm = "fn n => n + 1"
let waiting = "fn n => (Process.sleep (Time.fromSeconds 1); n)"

(* [here] in a callback, or in an annotated function, and [elsewhere] outside. *)
let as_callback declares here elsewhere =
  declares ^ with_probe (Printf.sprintf "(ignore (%s); ignore (Probe.take (d, fn _ => %s)))" elsewhere here)

let as_annotated declares here elsewhere =
  Printf.sprintf "%s@nosuspend fun quiet () = %s\n" declares here
  ^ with_probe (Printf.sprintf "ignore (%s + quiet ())" elsewhere)

let given_functions =
  let holds { way; declares; gives; path } =
    let to_wait = (if path = "" then "" else path ^ " -> ") ^ "fn -> sleep -> a sleep waits" in
    [ ("a callback whose function that waits is " ^ way,
       refused (as_callback declares (gives waiting) "1") (waits "take" ("fn -> " ^ to_wait)));
      ("an annotated function whose function that waits is " ^ way,
       refused (as_annotated declares (gives waiting) "1")
         ("quiet is annotated @nosuspend, but quiet -> " ^ to_wait)) ]
  and accepted way declares here elsewhere =
    [ ("a callback whose function that does not is " ^ way,
       refused (as_callback declares here elsewhere) (no_scope "take"));
      ("an annotated function whose function that does not is " ^ way,
       admitted (as_annotated declares here elsewhere)) ]
  in
  List.concat_map holds (followed @ of_unknown_origin)
  @ List.concat_map
      (fun { way; declares; gives; _ } -> accepted way declares (gives calm) (gives waiting))
      followed
  @ List.concat_map
      (fun { way; declares; gives; path } ->
        ( "a callback beside a function that waits, " ^ way,
          refused (as_callback declares (gives calm) (gives waiting)) (waits "take" ("fn -> " ^ path)) )
        :: accepted way declares (gives calm) "1")
      of_unknown_origin

(* A chain of calls that doubles with each function: the diagnostic is as short
   as for any other, and no slower. *)
let doubled =
  let level i =
    Printf.sprintf "fun h%d (p : int -> int) : int = h%d (fn _ => h%d p)\n" (i + 1) i i
  in
  "fun h0 (p : int -> int) : int = p 1\n" ^ String.concat "" (List.init 70 level)

let doubled_chain body () =
  match built (doubled ^ body) with
  | Error (Refused [ text ]) ->
      Alcotest.(check bool) "the end of the path" true
        (match Str.search_forward (Str.regexp_string " -> ... -> sleep -> a sleep waits at ") text 0 with
        | (_ : int) -> true
        | exception Not_found -> false);
      Alcotest.(check bool) "a short text" true (String.length text < 1000)
  | Ok _ | Error (Refused _ | Internal _) -> Alcotest.fail "one refusal"

(* A kind whose structure is the Basis's own, and what a Basis declares over it:
   the kind's type, one of its operations, and a function over another. *)
let lamp =
  let text =
    "structure = \"Lamp\"\n\
     basis = true\n\
     [kind.light]\n\
     ends = [\"off\"]\n\
     default_end = \"off\"\n\
     [kind.light.operations]\n\
     set = { form = \"call\", arguments = [\"bool\"], price = 1 }\n\
     level = { form = \"call\", results = [\"u8\"], price = 1, errors = { Lost = [] } }\n"
  in
  match Kind.read ~path:"lamp.toml" text with
  | Ok structure -> structure
  | Error reason -> failwith reason

let over_lamp =
  "structure Lamp = struct\n\
  \  type light = Lamp.light\n\
  \  val set = Lamp.set\n\
  \  fun isLit light = case Lamp.level light of Ok n => n > 0w0 | Err Lamp.Level.Lost => false\n\
   end\n"

(* [text] typed after the Basis and [added] to it, or what it is refused with. *)
let over_a_kind ?(added = over_lamp) text =
  let parsed text = Result.get_ok (Parse.program ~path:"p.sml" text) in
  Infer.app
    ~basis:(Basis.declarations () @ parsed added)
    ~kinds:(lamp :: App_fixture.kinds) ~services:[] (parsed text)
  |> Result.map_error Type_error.describe

let library_over_a_kind () =
  let is what expected text =
    match over_a_kind text with
    | Ok _ -> Alcotest.failf "%s: admitted" what
    | Error refusal -> Alcotest.(check string) what expected refusal
  in
  (match
     over_a_kind
       "fun main ({lamp, led} : {lamp : Lamp.light, led : Pin.output}) =\n\
       \  (Lamp.set (lamp, true); Pin.set (led, Lamp.isLit lamp))\n"
   with
  | Error refusal -> Alcotest.fail refusal
  | Ok closed ->
      let stages = Result.bind (Result.map_error (fun _ -> ()) (Match_check.closed closed)) in
      Alcotest.(check bool) "compiled on" true
        (Result.is_ok (stages (fun checked -> Result.map_error (fun _ -> ()) (Write_back.program checked)))));
  is "a hidden operation" "p.sml:1:9: this name is not bound" "val f = Lamp.level\n";
  is "a hidden error's structure" "p.sml:1:9: this structure name is not bound" "val e = Lamp.Level.Lost\n";
  is "a mismatch"
    "p.sml:1:51: type mismatch in the argument of an application: expected Pin.output * bool, found \
     Lamp.light * bool"
    "fun main ({lamp} : {lamp : Lamp.light}) = Pin.set (lamp, true)\n"

(* What the Basis does not declare no program sees, the structure included. *)
let made_structure_hidden () =
  let refusal name =
    match over_a_kind ~added:"" (Printf.sprintf "val f = %s.set\n" name) with
    | Ok _ -> Alcotest.failf "%s is bound" name
    | Error refusal -> refusal
  in
  Alcotest.(check string) "as any unbound name" (refusal "Limp") (refusal "Lamp")

(* No type of an operation's operands or answer but its callback's holds
   anything that is an address: a scalar, the device, a tuple or a result of
   these, or the error's own type, which is made of scalars. *)
let rec carries_an_address ty =
  match Types.view ty with
  | Function _ | Variable _ -> false
  | Tuple parts -> List.exists carries_an_address parts
  | Record fields -> List.exists (fun ({ field_ty; _ } : Types.field) -> carries_an_address field_ty) fields
  | Constructed { tycon; args } -> (
      match Types.tycon_name tycon with
      | "error" | "device" | "bool" | "i8" | "i16" | "int" | "i64" | "u8" | "u16" | "u32" | "u64" ->
          false
      | "result" -> List.exists carries_an_address args
      | _ -> true)

let no_address () =
  let closed =
    match Parse.program ~path:"p.sml" "" with
    | Error _ -> Alcotest.fail "the empty program"
    | Ok program -> (
        match
          Infer.app ~basis:(Basis.declarations ()) ~kinds:App_fixture.kinds ~services:[] program
        with
        | Ok closed -> closed
        | Error error -> Alcotest.fail (Type_error.describe error))
  in
  let check (call : Device_kind.call) =
    let structure = List.hd (String.split_on_char '.' call.kind) in
    let bound = Option.get (Env.find_structure closed.environment [ structure ]) in
    match Env.find bound call.called.operation with
    | Some (Value { scheme = { body; _ }; _ }) -> (
        match Types.view body with
        | Function { domain; range } ->
            Alcotest.(check bool) (Device_kind.spelled call) false
              (carries_an_address domain || carries_an_address range)
        | Variable _ | Tuple _ | Record _ | Constructed _ -> Alcotest.fail "no function")
    | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
        Alcotest.fail "not bound as a function"
  in
  List.iter
    (fun ({ kinds; _ } : Device_kind.structure) ->
      List.iter (fun kind -> List.iter check (Device_kind.calls kind)) kinds)
    App_fixture.kinds

(* What the project file states goes into the image of the need, once. *)
let requested () =
  let image =
    match app ~lines:"d = \"D7\"\n" (with_probe "()") with
    | Ok built -> Result.get_ok (Driver.image built)
    | Error (Refused texts) -> Alcotest.fail (String.concat "\n" texts)
    | Error (Internal text) -> Alcotest.fail text
  in
  let request = "\000\000\001\002D7" in
  let rec count at =
    match Str.search_forward (Str.regexp_string request) image at with
    | place -> 1 + count (place + 1)
    | exception Not_found -> 0
  in
  Alcotest.(check int) "one" 1 (count 0);
  match app ~lines:"lamp = \"D7\"\n" (with_probe "()") with
  | Error (Refused [ text ]) ->
    Alcotest.(check string) "the whole line"
      "p.toml:14:1: [devices] lamp: no entry of the program takes a device of this name, only d \
       (Probe.device)"
      text
  | Ok _ | Error (Refused _ | Internal _) -> Alcotest.fail "a line of no field"

(* The registrations of a class: as many as the project file states, or else one
   for each device whose watch the program can set, and four for its timers and
   reply targets where it has any. *)
let two_watches = "Process.watch (d, self, M); Process.watch (led, self, M); ignore (Process.receive self)"

let of_two = entry "{d : Probe.device, led : Pin.output, spare : Pin.output}"

let settled_from stated body =
  let ({ classes; _ } : Manifest.t) as manifest = manifest (lines_of body) in
  let manifest =
    { manifest with
      classes =
        List.map
          (fun (c : Manifest.process_class) ->
            { c with registrations = stated; mailbox_bytes = None })
          classes }
  in
  match
    Driver.app Driver.chosen ~kinds:App_fixture.kinds ~manifest ~path:"p.sml" ("datatype msg = M\n" ^ body)
  with
  | Ok built -> built
  | Error (Refused texts) -> Alcotest.fail (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.fail text

let counted body expected () =
  let listing = Result.get_ok (Driver.listing (settled_from None body)) in
  let line = Str.regexp "registrations = \\([0-9]+\\)" in
  ignore (Str.search_forward line listing 0 : int);
  Alcotest.(check int) "the registrations" expected (int_of_string (Str.matched_group 1 listing))

let few () =
  let body = of_two ("(" ^ two_watches ^ ")") in
  Alcotest.(check (list string)) "enough" [] (Driver.warnings (settled_from (Some 3) body));
  match Driver.warnings (settled_from (Some 1) body) with
  | [ text ] ->
      Alcotest.(check string) "the warning"
        "p.toml:11:1: [[process]] registrations is 1, and the class is handed 3 of a kind of device \
         that the program watches, each watch taking one: a process that watches them all stops with \
         Quota; write registrations = 3, and one more for each timer and reply target, or remove \
         the line and the build writes it"
        text
  | texts -> Alcotest.failf "%d warnings" (List.length texts)

let () =
  let case (name, body) = Alcotest.test_case name `Quick (admitted body) in
  let refusal (name, body, reason) = Alcotest.test_case name `Quick (refused body reason) in
  Alcotest.run "Devices"
    [ ("admitted", List.map case admits);
      ( "refused",
        Alcotest.test_case "two processes with one device" `Quick
          (refused ~start:2 (with_probe "()")
             "so the class states start = 1 and slots = 1")
        :: List.map refusal refusals );
      ( "functions given to functions",
        List.map (fun (name, test) -> Alcotest.test_case name `Quick test) given_functions );
      ( "registrations",
        [ Alcotest.test_case "one for each device of a watched kind" `Quick
            (counted (of_two ("(" ^ two_watches ^ ")")) 3);
          Alcotest.test_case "none for a device of another kind" `Quick
            (counted (of_two "(ignore (Process.watch (d, self, M)); ignore (Process.receive self))") 1);
          Alcotest.test_case "beside those of timers" `Quick
            (counted
               (of_two
                  ("(ignore (Process.sendAfter (self, Time.fromSeconds 1, M)); " ^ two_watches ^ ")"))
               7);
          Alcotest.test_case "fewer stated than watches" `Quick few ] );
      ("requests", [ Alcotest.test_case "in the image" `Quick requested ]);
      ( "a chain that doubles",
        [ Alcotest.test_case "in an annotated function" `Quick
            (doubled_chain
               (Printf.sprintf "@nosuspend fun top () = h70 (%s)\n" waiting
               ^ with_probe "ignore (top ())"));
          Alcotest.test_case "in a callback" `Quick
            (doubled_chain
               (with_probe (Printf.sprintf "ignore (Probe.take (d, fn _ => h70 (%s)))" waiting))) ] );
      ( "a library over a kind",
        [ Alcotest.test_case "what a program has of it" `Quick library_over_a_kind;
          Alcotest.test_case "the made structure" `Quick made_structure_hidden ] );
      ("operations", [ Alcotest.test_case "no form carries an address" `Quick no_address ]) ]
