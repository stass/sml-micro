(* What a program can write with the structures of the kinds of device, and what
   it is refused: each program is an app of one process, built as smlmc builds
   one, with the kinds of App_fixture. *)

let classes : Manifest.process_class list =
  let text =
    "[app]\nmax_message_bytes = 48\n[[process]]\nname = \"p\"\nentry = \"main\"\nstart = 1\n\
     stack_bytes = 1024\nheap_space_bytes = 2048\nscratch_bytes = 1024\nmailbox_bytes = 128\n\
     registrations = 1\non_fault = \"stop\"\n"
  in
  match Manifest.read text with
  | Ok { classes; _ } -> classes
  | Error reason -> failwith reason

let built ?(classes = classes) body =
  Driver.app Driver.chosen ~kinds:App_fixture.kinds
    ~manifest:{ max_message_bytes = 48; classes }
    ~path:"p.sml"
    ("datatype msg = M\n" ^ body)

let admitted body () =
  match built body with
  | Ok _ -> ()
  | Error (Refused texts) -> Alcotest.failf "refused: %s" (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.failf "internal error: %s" text

let refused ?classes body reason () =
  let holds text =
    match Str.search_forward (Str.regexp_string reason) text 0 with
    | (_ : int) -> true
    | exception Not_found -> false
  in
  match built ?classes body with
  | Ok _ -> Alcotest.fail "admitted"
  | Error (Refused texts) when List.exists holds texts -> ()
  | Error (Refused texts) -> Alcotest.failf "refused for another reason: %s" (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.failf "internal error: %s" text

let entry parameters body = Printf.sprintf "fun main (%s, self : msg Process.mailbox) : unit = %s" parameters body
let with_probe = entry "{d : Probe.device}"

let no_scope operation =
  Printf.sprintf
    "Probe.device.%s is not compiled yet: the engine has no instruction for an operation whose \
     driver lends memory to a callback"
    operation

let twice : Manifest.process_class list =
  List.map (fun (stated : Manifest.process_class) -> { stated with start = 2; slots = 2 }) classes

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
    ( "a watch",
      with_probe "ignore (Process.watch (d, self, M))",
      "Process.watch is not compiled yet: the engine has no watch of a device" );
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
    ( "a kind that no class is handed",
      "fun f (p, on) = Pin.set (p, on)\n" ^ with_probe "List.app (fn p => f (p, true)) []",
      "Pin.output.set can never run: no process class of the app is handed a device" ) ]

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

(* A request goes into the image of the need of its field, once. *)
let requested () =
  let app requests =
    Driver.app ~requests Driver.chosen ~kinds:App_fixture.kinds
      ~manifest:{ max_message_bytes = 48; classes }
      ~path:"p.sml"
      ("datatype msg = M\n" ^ with_probe "()")
  in
  let image requests =
    match app requests with
    | Ok built -> Result.get_ok (Driver.image built)
    | Error _ -> Alcotest.fail "refused"
  in
  let request : Container.request = { device = "D7"; values = [ -2 ]; end_policy = 4 } in
  let bytes = "\001\000\004\002\254\255\255\255\255\255\255\255D7" in
  let holds image =
    match Str.search_forward (Str.regexp_string bytes) image 0 with
    | (_ : int) -> true
    | exception Not_found -> false
  in
  Alcotest.(check (pair bool bool)) "with and without" (true, false)
    (holds (image [ ("d", request) ]), holds (image []));
  match app [ ("lamp", request) ] with
  | _ -> Alcotest.fail "a request of no field"
  | exception Invalid_argument _ -> ()

let () =
  let case (name, body) = Alcotest.test_case name `Quick (admitted body) in
  let refusal (name, body, reason) = Alcotest.test_case name `Quick (refused body reason) in
  Alcotest.run "Devices"
    [ ("admitted", List.map case admits);
      ( "refused",
        Alcotest.test_case "two processes with one device" `Quick
          (refused ~classes:twice (with_probe "()")
             "so the class states start = 1 and slots = 1")
        :: List.map refusal refusals );
      ("requests", [ Alcotest.test_case "in the image" `Quick requested ]);
      ("operations", [ Alcotest.test_case "no form carries an address" `Quick no_address ]) ]
