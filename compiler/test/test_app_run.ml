(* The processes of an app as the evaluator runs them (App_run): what each act
   carries, what a schedule decides, and how a recorded run compares. *)

let class_ ?(start = 1) name : Manifest.process_class =
  {
    name;
    entry = { qualifiers = []; name };
    start;
    slots = start;
    memory = Normal;
    stack_bytes = 1024;
    heap_space_bytes = 1024;
    scratch_bytes = 0; mailbox_bytes = None; registrations = 0; restart = None;
  }

let app ?(limit = 64) ?(step_bound = Eval.step_bound) classes text =
  App_fixture.app ~step_bound { max_message_bytes = limit; classes } text

let slot slot : Value.address = { slot; generation = 0 }
let turn ?(supplied = App_run.Nothing) n : App_run.choice = { process = slot n; supplied }
let turns = List.map (fun n -> turn n)

let slots_text addresses =
  String.concat ", " (List.map (fun ({ slot; _ } : Value.address) -> string_of_int slot) addresses)

let ending_text : App_run.ending -> string = function
  | Quiet { waiting = [] } -> "quiet"
  | Quiet { waiting } -> "quiet, waiting: " ^ slots_text waiting
  | Schedule_ended { ready } -> "ready: " ^ slots_text ready
  | Misfit { choice; misfit } ->
      Printf.sprintf "choice %d: %s" choice
        (match misfit with
        | No_process -> "no process"
        | Waits -> "waits"
        | Not_a_send -> "not a send"
        | Not_a_resource_fault -> "not a resource fault")
  | Evaluation_stopped { process; stopped } ->
      Printf.sprintf "%s: %s" (slots_text [ process ]) (Eval.describe_stop stopped)

let text_of ({ events; ending } : App_run.run) =
  List.map App_run.describe_event events @ [ ending_text ending ]

let runs name app choices expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string)) "the run" expected (text_of (App_run.run (app ()) choices)))

(* Every run of the app to its end: each schedule that is ready for more is
   tried with each process that can act. *)
let every_run app =
  let rec extend reversed =
    let run = App_run.run app (turns (List.rev reversed)) in
    match run.ending with
    | Schedule_ended { ready } ->
        List.concat_map (fun ({ slot; _ } : Value.address) -> extend (slot :: reversed)) ready
    | Quiet _ -> [ run ]
    | Misfit _ | Evaluation_stopped _ -> Alcotest.fail (ending_text run.ending)
  in
  extend []

(* ---- Acts and schedules ---- *)

let ping_pong () =
  app [ class_ "ping"; class_ "pong" ]
    "datatype ball = Ball of int * int Process.pid\n\
     fun pong ((), self) : unit =\n\
     case Process.receive self of Ball (n, back) =>\n\
     (ignore (Process.send (back, n + 1)); pong ((), self))\n\
     fun ping ((), self) =\n\
     (ignore (Service.send (Services.pong, Ball (1, Process.self self)));\n\
     ignore (1 div (Process.receive self - 2)))"

let pong_waits =
  [
    "process 0.0 sends 01 00 00 00 00 00 00 00 00 00 00 00 to Services.pong";
    "process 1.0 receives 01 00 00 00 00 00 00 00 00 00 00 00";
    "process 1.0 sends 02 00 00 00 to process 0.0";
    "process 0.0 receives 02 00 00 00";
  ]

(* [ask] looks up a service that ends once it has a message, before the end and
   after it, and sends to the address it found first. *)
let looked_up () =
  app [ class_ "ask"; class_ "other" ]
    "fun other ((), self : int Process.mailbox) = ignore (Process.receive self)\n\
     fun ask ((), self : int Process.mailbox) =\n\
     let fun there p = case p of SOME _ => 1 | NONE => 0\n\
     val found = Service.whereis Services.other\n\
     val me = Service.whereis Services.ask\n\
     in (case (found, me) of\n\
     (SOME pid, SOME own) => (ignore (Process.send (pid, 5));\n\
     if own = Process.self self andalso own <> pid then ignore (Process.send (own, 6)) else ())\n\
     | _ => ()); ignore (Process.send (Process.self self, there (Service.whereis Services.other))) end"

let schedules =
  [
    runs "a service looked up, and after its process has ended" looked_up
      (turns [ 0; 0; 0; 0; 1; 1; 0; 0; 0 ])
      [ "process 0.0 looks up Services.other: process 1.0";
        "process 0.0 looks up Services.ask: process 0.0";
        "process 0.0 sends 05 00 00 00 to process 1.0";
        "process 0.0 sends 06 00 00 00 to process 0.0";
        "process 1.0 receives 05 00 00 00";
        "process 1.0 returns";
        "process 0.0 looks up Services.other: no process";
        "process 0.0 sends 00 00 00 00 to process 0.0";
        "process 0.0 returns";
        "quiet" ];
    runs "a request and its answer; a fault ends one process" ping_pong (turns [ 0; 1; 1; 0; 0 ])
      (pong_waits
      @ [ "process 0.0 ends with the fault DivideByZero"; "quiet, waiting: 1" ]);
    runs "a schedule that ends early" ping_pong (turns [ 0; 1; 1; 0 ])
      (pong_waits @ [ "ready: 0" ]);
    runs "a choice of a process that waits" ping_pong (turns [ 1 ]) [ "choice 0: waits" ];
    runs "a choice of a process that has ended" ping_pong (turns [ 0; 1; 1; 0; 0; 0 ])
      (pong_waits
      @ [ "process 0.0 ends with the fault DivideByZero"; "choice 5: no process" ]);
    runs "a full mailbox that no send meets" ping_pong
      [ turn 0; turn 1 ~supplied:Mailbox_full ]
      [ List.hd pong_waits; "choice 1: not a send" ];
    runs "a fault of the program supplied from outside" ping_pong
      [ turn 0 ~supplied:(Resource_fault Overflow) ]
      [ "choice 0: not a resource fault" ];
    runs "an app in which every process waits is quiet"
      (fun () ->
        app [ class_ "a"; class_ "b" ]
          "fun a ((), self : int Process.mailbox) = ignore (Process.receive self)\n\
           fun b ((), self : int Process.mailbox) = ignore (Process.receive self)")
      [] [ "quiet, waiting: 0, 1" ];
    runs "the slots of a started class come before a spawned one's"
      (fun () ->
        app [ { (class_ "main") with start = 0; slots = 2 }; class_ "main" ] "fun main () = 7")
      (turns [ 0; 0 ])
      [ "process 0.0 returns"; "choice 1: no process" ];
    runs "a process with no mailbox, and several of one class"
      (fun () -> app [ class_ "main" ~start:2 ] "fun main () = 7")
      (turns [ 1; 0 ])
      [ "process 1.0 returns"; "process 0.0 returns"; "quiet" ];
    runs "a process that recurses past the evaluator's depth"
      (fun () ->
        app [ class_ "main" ]
          "fun down (n : int) : int = 1 + down (n + 1)\nfun main () = ignore (down 0)")
      (turns [ 0 ])
      [
        "0: more than 100000 evaluations open at once at p.sml:1:38, in the declaration at \
         p.sml:2:5";
      ];
    runs "a process that does not end within the steps"
      (fun () ->
        app ~step_bound:200_000 [ class_ "main" ]
          "fun loop () : unit = loop ()\nfun main () = loop ()")
      (turns [ 0 ])
      [
        "0: more than 200000 steps, the build-time step bound of all top-level values together \
         (do less work at build time, or compute the value in the process) at p.sml:1:10, in \
         the declaration at p.sml:2:5";
      ];
  ]

(* ---- Every interleaving of two senders ---- *)

(* Each of two senders sends its two numbers, and the receiver keeps what it
   takes in a number, a digit each, which it sends to itself. *)
let two_senders () =
  app [ class_ "first"; class_ "second"; class_ "collect" ]
    "fun first () = (ignore (Service.send (Services.collect, 1 : int));\n\
     ignore (Service.send (Services.collect, 2)))\n\
     fun second () = (ignore (Service.send (Services.collect, 3 : int));\n\
     ignore (Service.send (Services.collect, 4)))\n\
     fun take (_, 0, kept) = kept\n\
     | take (self, n, kept) = take (self, n - 1, kept * 10 + Process.receive self)\n\
     fun collect ((), self : int Process.mailbox) =\n\
     ignore (Process.send (Process.self self, take (self, 4, 0)))"

let sent_by n ({ events; _ } : App_run.run) =
  List.filter_map
    (fun ({ process; act } : App_run.event) ->
      match act with
      | Sent { sent = Delivered bytes; _ } when process.slot = n -> Some bytes
      | Sent { sent = Delivered _ | Refused _; _ } | Received _ | Looked_up _ | Returned | Faulted _ -> None)
    events

let number bytes = Int32.to_int (String.get_int32_le bytes 0)

(* The digits the receiver kept, when every send of the run comes in its
   order. *)
let sends_in_order ({ events; _ } : App_run.run) =
  List.fold_left
    (fun kept ({ process; act } : App_run.event) ->
      match act with
      | Sent { sent = Delivered bytes; _ } when process.slot < 2 -> (kept * 10) + number bytes
      | Sent { sent = Delivered _ | Refused _; _ } | Received _ | Looked_up _ | Returned | Faulted _ -> kept)
    0 events

let interleavings () =
  let every = every_run (two_senders ()) in
  let kept run = List.map number (sent_by 2 run) in
  List.iter
    (fun run ->
      Alcotest.(check (list int)) "what arrived, in its order" [ sends_in_order run ] (kept run))
    every;
  Alcotest.(check (list int))
    "each order that keeps each sender's own"
    [ 1234; 1324; 1342; 3124; 3142; 3412 ]
    (List.sort_uniq Int.compare (List.concat_map kept every))

(* ---- The outcomes of a send ---- *)

(* The sender returns the index of each outcome as a message to itself. *)
let sends ?limit body =
  app ?limit [ class_ "main"; class_ "other" ]
    ("fun code (Ok ()) = 0 | code (Err Process.Full) = 1 | code (Err Process.Closed) = 2\n\
      | code (Err Process.TooLarge) = 3\n\
      fun other ((), self : string Process.mailbox) = ignore (Process.receive self)\n\
      fun main ((), self : int Process.mailbox) =\n\
      let fun tell n = ignore (Process.send (Process.self self, n)) in\n" ^ body ^ " end")

let outcomes =
  [
    runs "to a process that has ended"
      (fun () ->
        sends "tell (code (Service.send (Services.other, \"a\")));\n\
               tell (code (Service.send (Services.other, \"b\")))")
      (turns [ 0; 1; 1; 0; 0; 0 ])
      [
        "process 0.0 sends 01 00 00 00 61 to Services.other";
        "process 1.0 receives 01 00 00 00 61";
        "process 1.0 returns";
        "process 0.0 sends 00 00 00 00 to process 0.0";
        "process 0.0 is refused a send to Services.other: Closed";
        "process 0.0 sends 02 00 00 00 to process 0.0";
        "ready: 0";
      ];
    runs "of the limit, and of one byte more, a full mailbox after it"
      (fun () ->
        sends ~limit:6 "tell (code (Service.send (Services.other, \"ab\")));\n\
                        tell (code (Service.send (Services.other, \"abc\")))")
      [ turn 0; turn 0; turn 0 ~supplied:Mailbox_full; turn 0 ]
      [
        "process 0.0 sends 02 00 00 00 61 62 to Services.other";
        "process 0.0 sends 00 00 00 00 to process 0.0";
        "process 0.0 is refused a send to Services.other: TooLarge";
        "process 0.0 sends 03 00 00 00 to process 0.0";
        "ready: 0, 1";
      ];
    runs "to a mailbox that the schedule says is full"
      (fun () -> sends "tell (code (Service.send (Services.other, \"a\")))")
      [ turn 0 ~supplied:Mailbox_full; turn 0 ]
      [
        "process 0.0 is refused a send to Services.other: Full";
        "process 0.0 sends 01 00 00 00 to process 0.0";
        "ready: 0";
      ];
  ]

(* ---- Messages ---- *)

(* The one process sends [value] to itself, takes it and faults unless [holds]
   is true of what arrived. *)
let arrives name ~ty ~value ~check:holds ~bytes =
  Alcotest.test_case name `Quick (fun () ->
      let app =
        app [ class_ "main" ]
          (Printf.sprintf
             "datatype shade = Red | Green of u8 | Blue of {b : bool, a : int option}\n\
              datatype 'a only = Only of 'a\n\
              structure Sealed :> sig type t val make : i16 -> t val value : t -> i16 end =\n\
              struct type t = i16 fun make n = n fun value n = n end\n\
              fun main ((), self : (%s) Process.mailbox) =\n\
              let val _ = Process.send (Process.self self, %s) in\n\
              if (%s) (Process.receive self) then () else ignore (1 div 0) end"
             ty value holds)
      in
      Alcotest.(check (list string))
        "the run"
        [
          "process 0.0 sends " ^ bytes ^ " to process 0.0";
          "process 0.0 receives " ^ bytes;
          "process 0.0 returns";
          "quiet";
        ]
        (text_of (App_run.run app (turns [ 0; 0; 0 ]))))

let messages =
  [
    arrives "integers of each width" ~ty:"u8 * i8 * u16 * i32 * u64 * i64"
      ~value:"(255, ~1, 258, ~2, 0wxFFFFFFFFFFFFFFFF, ~3)"
      ~check:"fn (a, b, c, d, e, f) => a = 255 andalso b = ~1 andalso c = 258 andalso d = ~2 \
              andalso e = 0wxFFFFFFFFFFFFFFFF andalso f = ~3"
      ~bytes:"ff ff 02 01 fe ff ff ff ff ff ff ff ff ff ff ff fd ff ff ff ff ff ff ff";
    arrives "floats keep their pattern" ~ty:"real * f32" ~value:"(~0.0, 1.5)"
      ~check:"fn (a, b) => Real.toBits a = 0wx8000000000000000 andalso F32.toBits b = 0wx3FC00000"
      ~bytes:"00 00 00 00 00 00 00 80 00 00 c0 3f";
    arrives "a unit has no bytes" ~ty:"unit" ~value:"()" ~check:"fn () => true"
      ~bytes:"no bytes";
    arrives "a character and texts" ~ty:"char * string * bytes"
      ~value:"(#\"a\", \"bc\", Bytes.buildHeap <<1:u8, 2:u8>>)"
      ~check:"fn (a, b, c) => a = #\"a\" andalso b = \"bc\" andalso Bytes.length c = 2"
      ~bytes:"61 02 00 00 00 62 63 02 00 00 00 01 02";
    arrives "a record goes in the order of its labels" ~ty:"{b : u8, a : bool}"
      ~value:"{b = 7, a = true}" ~check:"fn {a, b} => a andalso b = 7" ~bytes:"01 07";
    arrives "constructors" ~ty:"shade * shade * shade"
      ~value:"(Red, Green 5, Blue {b = true, a = SOME 9})"
      ~check:"fn (Red, Green 5, Blue {b = true, a = SOME 9}) => true | _ => false"
      ~bytes:"00 01 05 02 01 09 00 00 00 01";
    arrives "one constructor has no number" ~ty:"shade only" ~value:"Only Red"
      ~check:"fn Only Red => true | _ => false" ~bytes:"00";
    arrives "an abstract type goes as what it stands for" ~ty:"Sealed.t" ~value:"Sealed.make 3"
      ~check:"fn t => Sealed.value t = 3" ~bytes:"03 00";
    arrives "a vector" ~ty:"(u8 * bool) vector" ~value:"Vector.fromList [(1, true), (2, false)]"
      ~check:"fn v => Vector.length v = 2 andalso #1 (Vector.sub (v, 1)) = 2"
      ~bytes:"02 00 00 00 01 01 02 00";
  ]

(* A type no message has is refused by the build; the evaluator, handed one,
   stops and never passes the object on. *)
let shared_ref () =
  let app =
    app [ class_ "main"; class_ "other" ]
      "fun other ((), self : int ref Process.mailbox) = Process.receive self := 1\n\
       fun main () =\n\
       let val cell = ref 0 in\n\
       (ignore (Service.send (Services.other, cell)); ignore (1 div !cell)) end"
  in
  match App_run.run app (turns [ 0; 1; 0 ]) with
  | exception Internal_error.Stop { what; _ } ->
      Alcotest.(check string)
        "the stop" "Eval: a message that holds a ref, which has no bytes" what
  | run -> Alcotest.fail (String.concat "\n" (text_of run))

(* ---- Regions and addresses ---- *)

let places =
  [
    runs "a message built in a region outlives it at its receiver"
      (fun () ->
        app [ class_ "main"; class_ "other" ]
          "fun other ((), self : bytes Process.mailbox) =\n\
           let val kept = ref (Bytes.buildHeap <<>>) in kept := Process.receive self;\n\
           if Bytes.length (!kept) = 2 then () else ignore (1 div 0) end\n\
           fun main () = region r limit 64 in\n\
           ignore (Service.send (Services.other, Bytes.buildIn (r, <<97:u8, 98:u8>>))) end")
      (turns [ 0; 0; 1; 1 ])
      [
        "process 0.0 sends 02 00 00 00 61 62 to Services.other";
        "process 0.0 returns";
        "process 1.0 receives 02 00 00 00 61 62";
        "process 1.0 returns";
        "quiet";
      ];
    runs "receiveIn makes the message in its region"
      (fun () ->
        app [ class_ "main" ]
          "fun main ((), self : string Process.mailbox) =\n\
           (ignore (Process.send (Process.self self, \"ab\"));\n\
           if (region r limit 64 in String.size (Process.receiveIn (r, self)) end) = 2 then ()\n\
           else ignore (1 div 0))")
      (turns [ 0; 0; 0 ])
      [
        "process 0.0 sends 02 00 00 00 61 62 to process 0.0";
        "process 0.0 receives 02 00 00 00 61 62";
        "process 0.0 returns";
        "quiet";
      ];
    runs "a value without an object outlives the region it was received in"
      (fun () ->
        app [ class_ "main" ]
          "fun main ((), self : (bool * u8 option * bool vector) Process.mailbox) =\n\
           let val kept = ref (false, NONE) in\n\
           (ignore (Process.send (Process.self self, (true, SOME 3, Vector.fromList [true])));\n\
           region r limit 64 in case Process.receiveIn (r, self) of (a, b, v) =>\n\
           (kept := (a, b); ignore (1 div Vector.length v)) end;\n\
           (case !kept of (true, SOME 3) => () | _ => ignore (1 div 0))) end")
      (turns [ 0; 0; 0 ])
      [
        "process 0.0 sends 01 01 03 01 00 00 00 01 to process 0.0";
        "process 0.0 receives 01 01 03 01 00 00 00 01";
        "process 0.0 returns";
        "quiet";
      ];
    runs "a message of receiveIn kept past its region stops"
      (fun () ->
        app [ class_ "main" ]
          "fun main ((), self : string Process.mailbox) =\n\
           let val kept = ref \"\" in\n\
           (ignore (Process.send (Process.self self, \"ab\"));\n\
           region r limit 64 in kept := Process.receiveIn (r, self) end) end")
      (turns [ 0; 0; 0 ])
      [
        "process 0.0 sends 02 00 00 00 61 62 to process 0.0";
        "process 0.0 receives 02 00 00 00 61 62";
        "0: a value of region r (the block at p.sml:4:1) stored into a ref, which may hold only \
         values that reach no region at p.sml:4:22, in the declaration at p.sml:1:5";
      ];
    runs "addresses are equal exactly when they name one process"
      (fun () ->
        app [ class_ "a"; class_ "b" ]
          "datatype hello = Hello of hello Process.pid\n\
           fun a ((), self) = ignore (Service.send (Services.b, Hello (Process.self self)))\n\
           fun b ((), self) =\n\
           let val mine = Process.self self\n\
           val () = ignore (Process.send (mine, Hello mine))\n\
           val Hello first = Process.receive self\n\
           val Hello second = Process.receive self in\n\
           if first <> mine andalso second = mine then () else ignore (1 div 0) end")
      (turns [ 0; 1; 1; 1; 1 ])
      [
        "process 0.0 sends 00 00 00 00 00 00 00 00 to Services.b";
        "process 1.0 sends 01 00 00 00 00 00 00 00 to process 1.0";
        "process 1.0 receives 00 00 00 00 00 00 00 00";
        "process 1.0 receives 01 00 00 00 00 00 00 00";
        "process 1.0 returns";
        "ready: 0";
      ];
  ]

(* ---- A recorded run compared ---- *)

let recorded choices edit whole : App_run.recording =
  { events = edit (App_run.run (ping_pong ()) choices).events; whole }

let compares name ?(app = ping_pong) recording expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check string)
        "the verdict" expected
        (App_run.describe_verdict (App_run.compare (app ()) (recording ()))))

let to_the_end = turns [ 0; 1; 1; 0; 0 ]
let same events = events

let replaced number act events =
  List.mapi
    (fun i (event : App_run.event) -> if i = number then { event with act } else event)
    events

let endless = "fun loop () : unit = loop ()\nfun first () = loop ()\nfun second () = ()"

(* That the app was quiet is false of a process that returns, whatever is known
   of the one before or after it. *)
let not_quiet name classes =
  compares name
    ~app:(fun () -> app ~step_bound:200_000 (List.map (fun name -> class_ name) classes) endless)
    (fun () -> { events = []; whole = true })
    (Printf.sprintf
       "differs at event 0: recorded: every process waits or has ended; evaluated: process %d.0 \
        returns"
       (if classes = [ "first"; "second" ] then 1 else 0))

let comparisons =
  [
    not_quiet "a process that acts after one that is undecided" [ "first"; "second" ];
    not_quiet "a process that acts before one that is undecided" [ "second"; "first" ];
    compares "a recorded name that is no name"
      (fun () ->
        recorded to_the_end
          (replaced 0 (Sent { destination = To_service { class_name = "x\027[2J\n" }; sent = Refused Full }))
          true)
      "differs at event 0: recorded: process 0.0 is refused a send to Services.x\\027[2J\\010: \
       Full; evaluated: process 0.0 is refused a send to Services.pong: Full";
    compares "the same run" (fun () -> recorded to_the_end same true) "agrees";
    compares "a record that was cut"
      (fun () -> recorded (turns [ 0; 1 ]) same false)
      "agrees as far as the record goes";
    compares "a run said to be quiet too early"
      (fun () -> recorded (turns [ 0; 1; 1; 0 ]) same true)
      "differs at event 4: recorded: every process waits or has ended; evaluated: process 0.0 \
       ends with the fault DivideByZero";
    compares "other bytes"
      (fun () -> recorded to_the_end (replaced 1 (Received "\002")) true)
      "differs at event 1: recorded: process 1.0 receives 02; evaluated: process 1.0 receives 01 \
       00 00 00 00 00 00 00 00 00 00 00";
    compares "a receive from an empty mailbox"
      (fun () -> recorded to_the_end List.tl true)
      "differs at event 0: recorded: process 1.0 receives 01 00 00 00 00 00 00 00 00 00 00 00; \
       evaluated: the process waits for a message";
    compares "a full mailbox is the record's to say"
      (fun () -> recorded [ turn 0 ~supplied:Mailbox_full ] same true)
      "agrees";
    compares "a send recorded where the program receives"
      (fun () ->
        recorded to_the_end
          (replaced 1
             (Sent { destination = To_process (slot 0); sent = Refused Full }))
          true)
      "differs at event 1: recorded: process 1.0 is refused a send to process 0.0: Full; \
       evaluated: process 1.0 receives 01 00 00 00 00 00 00 00 00 00 00 00";
    compares "a send refused with no reason for it"
      (fun () ->
        recorded to_the_end
          (replaced 0
             (Sent { destination = To_service { class_name = "pong" }; sent = Refused Closed }))
          true)
      "differs at event 0: recorded: process 0.0 is refused a send to Services.pong: Closed; \
       evaluated: process 0.0 sends 01 00 00 00 00 00 00 00 00 00 00 00 to Services.pong";
    compares "a resource fault cuts its process"
      (fun () -> recorded [ turn 0; turn 1 ~supplied:(Resource_fault Heap_limit) ] same true)
      "agrees as far as the record goes";
    compares "a fault the program does not have"
      (fun () -> recorded to_the_end (replaced 4 (Faulted Overflow)) true)
      "differs at event 4: recorded: process 0.0 ends with the fault Overflow; evaluated: \
       process 0.0 ends with the fault DivideByZero";
    compares "a bound of the evaluator decides nothing"
      ~app:(fun () ->
        app ~step_bound:200_000 [ class_ "main" ]
          "fun loop () : unit = loop ()\nfun main () = loop ()")
      (fun () -> { events = [ { process = slot 0; act = Returned } ]; whole = true })
      "undecided at event 0 of process 0.0: more than 200000 steps, the build-time step bound of \
       all top-level values together (do less work at build time, or compute the value in the \
       process) at p.sml:1:10, in the declaration at p.sml:2:5";
  ]

(* ---- What a run leaves behind ---- *)

(* A process that waits at the end of a run has a deep stack, which the end of
   the run frees: the process's resident memory stays level over many runs. *)
let resident_kib () =
  let channel =
    Unix.open_process_args_in "ps" [| "ps"; "-o"; "rss="; "-p"; string_of_int (Unix.getpid ()) |]
  in
  let line = In_channel.input_all channel in
  ignore (Unix.close_process_in channel : Unix.process_status);
  int_of_string (String.trim line)

let stacks_freed () =
  let app =
    app [ class_ "main" ]
      "fun wait (self, 0 : int) : int = Process.receive self\n\
       | wait (self, n) = 1 + wait (self, n - 1)\n\
       fun main ((), self : int Process.mailbox) = ignore (wait (self, 2000))"
  in
  let runs count =
    for _ = 1 to count do
      ignore (App_run.run app [] : App_run.run);
      ignore (App_run.compare app { events = []; whole = true } : App_run.verdict)
    done;
    Gc.full_major ();
    resident_kib ()
  in
  let before = runs 100 in
  let after = runs 200 in
  if after - before > 60_000 then
    Alcotest.failf "resident memory grew from %d to %d KiB" before after

let () =
  Alcotest.run "app_run"
    [
      ("schedules", schedules);
      ( "interleavings",
        [ Alcotest.test_case "two senders, one receiver" `Quick interleavings ] );
      ("sends", outcomes);
      ("messages", messages @ [ Alcotest.test_case "a ref is not shared" `Quick shared_ref ]);
      ("regions and addresses", places);
      ("a recorded run", comparisons);
      ("memory", [ Alcotest.test_case "the stacks of waiting processes" `Quick stacks_freed ]);
    ]
