(* The processes of an app as the evaluator runs them (App_run): what each act
   carries, what a schedule decides, and how a recorded run compares. *)

let class_ ?(start = 1) ?registrations name : Manifest.process_class =
  {
    name;
    entry = { qualifiers = []; name };
    start;
    slots = start;
    memory = Normal;
    stack_bytes = Some 1024;
    heap_space_bytes = Some 1024;
    scratch_bytes = 0; mailbox_bytes = None; registrations; restart = None; table = App_fixture.no_table;
  }

let app ?(limit = 64) ?(step_bound = Eval.step_bound) classes text =
  App_fixture.app ~step_bound { max_message_bytes = limit; classes; devices = App_fixture.no_devices; app = App_fixture.no_table } text

let slot slot : Value.address = { slot; generation = 0 }
let turn ?(supplied = App_run.Nothing) n : App_run.choice = Turn { process = slot n; supplied }
let turns = List.map (fun n -> turn n)

let slots_text addresses =
  String.concat ", " (List.map (fun ({ slot; _ } : Value.address) -> string_of_int slot) addresses)

let ending_text : App_run.ending -> string = function
  | Quiet { waiting = [] } -> "quiet"
  | Quiet { waiting } -> "quiet, waiting: " ^ slots_text waiting
  | Sleeps { waiting; wake } -> Printf.sprintf "until %d, waiting: %s" wake (slots_text waiting)
  | Schedule_ended { ready; due = [] } -> "ready: " ^ slots_text ready
  | Schedule_ended { ready; due } ->
      Printf.sprintf "ready: %s; due: %s" (slots_text ready)
        (String.concat ", "
           (List.map (fun ({ token; _ } : App_run.timer) -> string_of_int token) due))
  | Misfit { choice; misfit } ->
      Printf.sprintf "choice %d: %s" choice
        (match misfit with
        | No_process -> "no process"
        | Waits -> "waits"
        | Not_a_send -> "not a send"
        | Not_a_resource_fault -> "not a resource fault"
        | Not_due -> "not due"
        | Not_watched -> "not watched"
        | Not_a_call -> "not a call"
        | Not_a_reading -> "not a reading")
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
    | Schedule_ended { ready; due = [] } ->
        List.concat_map (fun ({ slot; _ } : Value.address) -> extend (slot :: reversed)) ready
    | Quiet _ -> [ run ]
    | Schedule_ended _ | Sleeps _ | Misfit _ | Evaluation_stopped _ ->
        Alcotest.fail (ending_text run.ending)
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

(* What an event is to a mailbox: the clock read, bytes that arrive in it and
   the process that sent them, bytes taken from it, or a receive that gives up. *)
type seen =
  | Clock of int
  | Arrives of { from : int option; bytes : string }
  | Takes of { from_timer : bool; bytes : string }
  | Gives_up
  | Other

let seen : App_run.event -> seen = function
  | Observed clock -> Clock clock
  | Fired { count; _ } -> Arrives { from = None; bytes = String.make count '\001' }
  | Signaled _ -> Arrives { from = None; bytes = "\001" }
  | Acted { process; act } -> (
      match act with
      | Sent { sent = Delivered bytes; _ } -> Arrives { from = Some process.slot; bytes }
      | Received bytes -> Takes { from_timer = false; bytes }
      | Received_from_timer { bytes; _ } | Received_signal { bytes; _ } -> Takes { from_timer = true; bytes }
      | Gave_up -> Gives_up
      | Sent { sent = Refused _; _ }
      | Expected _ | Replied _ | Received_answer _ | Removed_marker | Made_instant _ | Slept | Called _ | Watched _
      | Registered _ | Canceled _ | Looked_up _ | Returned | Faulted _ ->
          Other)

let sent_by n ({ events; _ } : App_run.run) =
  List.filter_map
    (fun event ->
      match seen event with
      | Arrives { from; bytes } when from = Some n -> Some bytes
      | Arrives _ | Clock _ | Takes _ | Gives_up | Other -> None)
    events

let number bytes = Int32.to_int (String.get_int32_le bytes 0)

(* The digits the receiver kept, when every send of the run comes in its
   order. *)
let sends_in_order ({ events; _ } : App_run.run) =
  List.fold_left
    (fun kept event ->
      match seen event with
      | Arrives { from = Some (0 | 1); bytes } -> (kept * 10) + number bytes
      | Arrives _ | Clock _ | Takes _ | Gives_up | Other -> kept)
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
    (fun i (event : App_run.event) : App_run.event ->
      match event with
      | Acted { process; act = _ } when i = number -> Acted { process; act }
      | Acted _ | Observed _ | Fired _ | Signaled _ -> event)
    events

let endless = "fun loop () : unit = loop ()\nfun first () = loop ()\nfun second () = ()"

(* That the app was quiet is false of a process that returns, whatever is known
   of the one before or after it. *)
let not_quiet name classes =
  compares name
    ~app:(fun () -> app ~step_bound:200_000 (List.map (fun name -> class_ name) classes) endless)
    (fun () -> { events = []; whole = true })
    (Printf.sprintf
       "differs at event 0: recorded: nothing happens again; evaluated: process %d.0 \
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
      "differs at event 4: recorded: nothing happens again; evaluated: process 0.0 \
       ends with the fault DivideByZero";
    compares "other bytes"
      (fun () -> recorded to_the_end (replaced 1 (Received "\002")) true)
      "differs at event 1: recorded: process 1.0 receives 02; evaluated: process 1.0 receives 01 \
       00 00 00 00 00 00 00 00 00 00 00";
    compares "a receive from an empty mailbox"
      (fun () -> recorded to_the_end List.tl true)
      "differs at event 0: recorded: process 1.0 receives 01 00 00 00 00 00 00 00 00 00 00 00; \
       evaluated: the process waits";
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
      (fun () -> { events = [ Acted { process = slot 0; act = Returned } ]; whole = true })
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

(* ---- Time ---- *)

(* A clock of 1,000 ticks a second, so a tick is a millisecond. *)

let observe clock = App_run.Observe clock
let fire ?(owner = 0) token = App_run.Fire { process = slot owner; token }

let timed ?(registrations = 2) ?limit text () =
  app ?limit [ class_ "main" ~registrations ] text

let main body =
  "fun ms n = Time.fromMilliseconds n\n\
   fun main ((), self : u8 Process.mailbox) : unit =\n" ^ body

(* A timer that fired is canceled and another takes its slot; the receive that
   follows can run before or after a peer's message arrives. *)
let replaced_timer () =
  app
    [ class_ "main" ~registrations:1; class_ "peer" ]
    (main
       "let val t = Process.sendAfter (self, ms 1, 0w1)\n\
        val _ = Time.deadline (ms 0)\n\
        in Process.cancel t; ignore (Process.sendAfter (self, ms 1, 0w2));\n\
        ignore (Process.receive self); ignore (Process.receive self) end\n\
        fun peer () = ignore (Service.send (Services.main, 0w5))")

let replaced_timer_fires = [ turn 0; observe 1; fire 1; turn 0; turn 0; turn 0 ]

let replaced_timer_fired =
  [ "process 0.0 registers timer 1, due at 1";
    "the clock is read: 1";
    "timer 1 of process 0.0 fires 1 times";
    "process 0.0 makes the instant 1";
    "process 0.0 cancels registration 1";
    "process 0.0 registers timer 2, due at 2" ]

(* Two messages wait before the wait begins; it sends on what it ends with. *)
let wait_until take =
  main
    ("let val limit = Time.deadline (ms 1) in\n\
      (ignore (Process.send (Process.self self, 0w7));\n\
      ignore (Process.send (Process.self self, 0w8));\n\
      case Process.receiveUntil (self, limit, fn n => " ^ take ^ ") of\n\
      SOME n => ignore (Process.send (Process.self self, n)) | NONE => ()) end")

let times =
  [
    runs "a deadline that comes, and one that has passed"
      (timed
         (main
            "let val limit = Time.deadline (ms 3) in\n\
             (ignore (Process.receiveBy (self, limit)); ignore (Process.receiveBy (self, limit))) \
             end"))
      [ turn 0; observe 3; turn 0; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 3";
        "the clock is read: 3";
        "process 0.0 receives nothing by its deadline";
        "process 0.0 receives nothing by its deadline";
        "process 0.0 returns";
        "quiet" ];
    runs "a process that waits for a deadline sleeps until then"
      (timed (main "ignore (Process.receiveBy (self, Time.deadline (ms 3)))"))
      [ turn 0; observe 2 ]
      [ "process 0.0 makes the instant 3"; "the clock is read: 2"; "until 3, waiting: 0" ];
    runs "a process that waits does not act before its deadline"
      (timed (main "ignore (Process.receiveBy (self, Time.deadline (ms 3)))"))
      [ turn 0; observe 2; turn 0 ]
      [ "process 0.0 makes the instant 3"; "the clock is read: 2"; "choice 2: waits" ];
    runs "a message that waits is taken after the deadline"
      (timed
         (main
            "let val limit = Time.deadline (ms 1) in\n\
             (ignore (Process.send (Process.self self, 0w7));\n\
             case Process.receiveBy (self, limit) of\n\
             SOME n => ignore (Process.send (Process.self self, n)) | NONE => ()) end"))
      [ turn 0; turn 0; observe 9; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 1";
        "process 0.0 sends 07 to process 0.0";
        "the clock is read: 9";
        "process 0.0 receives 07";
        "process 0.0 sends 07 to process 0.0";
        "ready: 0" ];
    runs "a wait ends with the first message that gives a result, past its instant too"
      (timed (wait_until "SOME n"))
      [ turn 0; turn 0; turn 0; observe 9; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 1";
        "process 0.0 sends 07 to process 0.0";
        "process 0.0 sends 08 to process 0.0";
        "the clock is read: 9";
        "process 0.0 receives 07";
        "process 0.0 sends 07 to process 0.0";
        "ready: 0" ];
    runs "a wait takes one message past its instant, and leaves the next"
      (timed (wait_until "if n = 0w8 then SOME n else NONE"))
      [ turn 0; turn 0; turn 0; observe 9; turn 0; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 1";
        "process 0.0 sends 07 to process 0.0";
        "process 0.0 sends 08 to process 0.0";
        "the clock is read: 9";
        "process 0.0 receives 07";
        "process 0.0 makes the instant 9";
        "process 0.0 returns";
        "quiet" ];
    runs "a wait goes on to the next message before its instant"
      (timed (wait_until "if n = 0w8 then SOME n else NONE"))
      [ turn 0; turn 0; turn 0; turn 0; turn 0; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 1";
        "process 0.0 sends 07 to process 0.0";
        "process 0.0 sends 08 to process 0.0";
        "process 0.0 receives 07";
        "process 0.0 makes the instant 0";
        "process 0.0 receives 08";
        "process 0.0 sends 08 to process 0.0";
        "ready: 0" ];
    runs "a wait in an empty mailbox ends at its instant"
      (timed (main "ignore (Process.receiveUntil (self, Time.deadline (ms 3), fn n => SOME n))"))
      [ turn 0; observe 3; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 3";
        "the clock is read: 3";
        "process 0.0 receives nothing by its deadline";
        "process 0.0 returns";
        "quiet" ];
    runs "a part of a tick counts as one, and an instant that has come"
      (timed
         "fun main () =\n\
          let val t = Time.deadline (Time.fromMicroseconds 1001) in\n\
          if Time.reached t then ignore (1 div 0) else\n\
          case Time.compare (Time.deadline (Time.fromSeconds 1), t) of\n\
          GREATER => if Time.reached t then () else ignore (1 div 0) | _ => ignore (1 div 0) end")
      [ turn 0; turn 0; turn 0; observe 2; turn 0; turn 0 ]
      [ "process 0.0 makes the instant 2";
        "process 0.0 makes the instant 0";
        "process 0.0 makes the instant 1000";
        "the clock is read: 2";
        "process 0.0 makes the instant 2";
        "process 0.0 returns";
        "quiet" ];
    runs "a deadline past the end of time never comes"
      (timed (main "ignore (Process.receiveBy (self, Time.deadline (ms 5)))"))
      [ observe (Logical_time.time_end - 1); turn 0 ]
      [ "the clock is read: 4611686018427387902";
        "process 0.0 makes the instant 4611686018427387903";
        "quiet, waiting: 0" ];
    runs "a clock that goes back" (timed (main "()")) [ observe 5; observe 4 ]
      [ "the clock is read: 5"; "choice 1: not a reading" ];
    runs "a clock at its end" (timed (main "()")) [ observe Logical_time.time_end ]
      [ "choice 0: not a reading" ];
    runs "a negative count of seconds"
      (timed "fun back (n : int) = Time.fromSeconds (n - 1)\n\
              fun main () = ignore (Time.deadline (back 0))")
      [ turn 0 ]
      [ "process 0.0 ends with the fault Overflow"; "quiet" ];
    runs "a timer that fires once, and its slot used again"
      (timed ~registrations:1
         (main
            "(ignore (Process.sendAfter (self, ms 2, 0w1)); ignore (Process.receive self);\n\
             ignore (Process.sendAfter (self, ms 0, 0w2)))"))
      [ turn 0; observe 2; fire 1; turn 0; turn 0; fire 2 ]
      [ "process 0.0 registers timer 1, due at 2";
        "the clock is read: 2";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 receives 01 from timer 1, 0 missed";
        "process 0.0 registers timer 2, due at 3";
        "choice 5: not due" ];
    runs "ticks served late, and ticks that merge in the mailbox"
      (timed (main "(ignore (Process.sendEvery (self, ms 2, 0w1)); ignore (Process.receive self);\n\
                    ignore (Process.receive self))"))
      [ turn 0; observe 5; fire 2; observe 6; fire 2; turn 0; observe 9; fire 2; turn 0 ]
      [ "process 0.0 registers timer 2, due at 2";
        "the clock is read: 5";
        "timer 2 of process 0.0 fires 2 times";
        "the clock is read: 6";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 01 from timer 2, 2 missed";
        "the clock is read: 9";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 01 from timer 2, 0 missed";
        "ready: 0" ];
    runs "a timer canceled before it fires"
      (timed
         (main
            "let val t = Process.sendAfter (self, ms 2, 0w1)\n\
             in Process.cancel t; Process.cancel t; ignore (Process.receive self) end"))
      [ turn 0; turn 0; turn 0; observe 2 ]
      [ "process 0.0 registers timer 2, due at 2";
        "process 0.0 cancels registration 2";
        "process 0.0 cancels registration 2";
        "the clock is read: 2";
        "quiet, waiting: 0" ];
    runs "a timer canceled after it fired delivers nothing"
      (timed
         (main
            "let val t = Process.sendEvery (self, ms 2, 0w1)\n\
             in ignore (Time.reached (Time.deadline (ms 0))); Process.cancel t;\n\
             ignore (Process.receive self) end"))
      [ turn 0; observe 2; fire 2; turn 0; turn 0; turn 0; turn 0 ]
      [ "process 0.0 registers timer 2, due at 2";
        "the clock is read: 2";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 makes the instant 2";
        "process 0.0 makes the instant 2";
        "process 0.0 cancels registration 2";
        "process 0.0 removes the place of a canceled registration";
        "quiet, waiting: 0" ];
    runs "a new timer in a canceled one's slot fires in its place"
      (timed ~registrations:1
         (main
            "let val t = Process.sendAfter (self, ms 1, 0w1)\n\
             in ignore (Process.send (Process.self self, 0w5)); Process.cancel t;\n\
             ignore (Process.sendAfter (self, ms 1, 0w2)); ignore (Process.receive self);\n\
             ignore (Process.receive self) end"))
      [ turn 0; observe 1; fire 1; turn 0; turn 0; turn 0; observe 2; fire 2; turn 0; turn 0 ]
      [ "process 0.0 registers timer 1, due at 1";
        "the clock is read: 1";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 sends 05 to process 0.0";
        "process 0.0 cancels registration 1";
        "process 0.0 registers timer 2, due at 2";
        "the clock is read: 2";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 02 from timer 2, 0 missed";
        "process 0.0 receives 05";
        "ready: 0" ];
    runs "a receive that gives up leaves no place to a later timer"
      (timed ~registrations:1
         (main
            "let val t = Process.sendAfter (self, ms 1, 0w1)\n\
             val now = Time.deadline (ms 0)\n\
             in Process.cancel t; ignore (Process.receiveBy (self, now));\n\
             ignore (Process.send (Process.self self, 0w5));\n\
             ignore (Process.sendAfter (self, ms 1, 0w2)); ignore (Process.receive self) end"))
      [ turn 0; observe 1; fire 1; turn 0; turn 0; turn 0; turn 0; turn 0; turn 0; observe 2; fire 2;
        turn 0 ]
      [ "process 0.0 registers timer 1, due at 1";
        "the clock is read: 1";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 makes the instant 1";
        "process 0.0 cancels registration 1";
        "process 0.0 removes the place of a canceled registration";
        "process 0.0 receives nothing by its deadline";
        "process 0.0 sends 05 to process 0.0";
        "process 0.0 registers timer 2, due at 2";
        "the clock is read: 2";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 05";
        "ready: 0" ];
    runs "a canceled timer's place kept until the receive runs" replaced_timer
      (replaced_timer_fires @ [ Turn { process = slot 1; supplied = Nothing }; observe 2; fire 2; turn 0 ])
      (replaced_timer_fired
      @ [ "process 1.0 sends 05 to Services.main";
          "the clock is read: 2";
          "timer 2 of process 0.0 fires 1 times";
          "process 0.0 receives 02 from timer 2, 0 missed";
          "ready: 0, 1" ]);
    runs "a canceled timer's place gone once the receive has run" replaced_timer
      (replaced_timer_fires
      @ [ turn 0; Turn { process = slot 1; supplied = Nothing }; observe 2; fire 2; turn 0 ])
      (replaced_timer_fired
      @ [ "process 0.0 removes the place of a canceled registration";
          "process 1.0 sends 05 to Services.main";
          "the clock is read: 2";
          "timer 2 of process 0.0 fires 1 times";
          "process 0.0 receives 05";
          "ready: 0, 1" ]);
    runs "a token kept past its timer cancels no later one"
      (timed ~registrations:1
         (main
            "let val old = Process.sendAfter (self, ms 1, 0w1)\n\
             in ignore (Process.receive self); ignore (Process.sendAfter (self, ms 1, 0w2));\n\
             Process.cancel old; ignore (Process.receive self) end"))
      [ turn 0; observe 1; fire 1; turn 0; turn 0; turn 0; observe 2; fire 2; turn 0 ]
      [ "process 0.0 registers timer 1, due at 1";
        "the clock is read: 1";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 receives 01 from timer 1, 0 missed";
        "process 0.0 registers timer 2, due at 2";
        "process 0.0 cancels registration 1";
        "the clock is read: 2";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 02 from timer 2, 0 missed";
        "ready: 0" ];
    runs "no slot free" (timed ~registrations:1 (main
         "(ignore (Process.sendEvery (self, ms 2, 0w1)); ignore (Process.sendAfter (self, ms 2, 0w1)))"))
      [ turn 0; turn 0 ]
      [ "process 0.0 registers timer 1, due at 2"; "process 0.0 ends with the fault Quota"; "quiet" ];
    runs "a timer's message above the limit"
      (timed ~limit:4
         "fun main ((), self : string Process.mailbox) =\n\
          ignore (Process.sendAfter (self, Time.fromSeconds 1, \"a long text\"))")
      [ turn 0 ]
      [ "process 0.0 ends with the fault Quota"; "quiet" ];
    runs "a timer's message in a region"
      (timed
         "fun main ((), self : bytes Process.mailbox) : unit =\n\
          (region r limit 64 in\n\
           ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Bytes.buildIn (r, <<7:u8>>)))\n\
           end; ignore (Process.receive self))")
      [ turn 0; observe 1; fire 2; turn 0 ]
      [ "process 0.0 registers timer 2, due at 1"; "the clock is read: 1";
        "timer 2 of process 0.0 fires 1 times";
        "process 0.0 receives 01 00 00 00 07 from timer 2, 0 missed"; "ready: 0" ];
    runs "a timer of a process that has ended" (timed (main "ignore (Process.sendAfter (self, ms 1, 0w1))"))
      [ turn 0; turn 0; observe 1; fire 2 ]
      [ "process 0.0 registers timer 2, due at 1"; "process 0.0 returns"; "the clock is read: 1";
        "choice 3: no process" ];
    runs "a program that keeps a deadline over the messages of its timer"
      (timed ~registrations:1
         "datatype message = Sample | Stop\n\
          val period = Time.fromMilliseconds 10\n\
          type sampler = {timer : Process.token, limit : Time.instant}\n\
          fun loop (self, state : sampler, n) =\n\
          case Process.receiveBy (self, #limit state) of\n\
          SOME Sample => loop (self, state, n + 1)\n\
          | SOME Stop => Process.cancel (#timer state)\n\
          | NONE => (Process.cancel (#timer state); if n = 2 then () else ignore (1 div 0))\n\
          fun main ((), self : message Process.mailbox) : unit =\n\
          loop (self, {timer = Process.sendEvery (self, period, Sample),\n\
          limit = Time.deadline (Time.fromMilliseconds 25)}, 0)")
      [ turn 0; turn 0; observe 10; fire 1; turn 0; observe 20; fire 1; turn 0; observe 25; turn 0;
        turn 0; turn 0 ]
      [ "process 0.0 registers timer 1, due at 10";
        "process 0.0 makes the instant 25";
        "the clock is read: 10";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 receives 00 from timer 1, 0 missed";
        "the clock is read: 20";
        "timer 1 of process 0.0 fires 1 times";
        "process 0.0 receives 00 from timer 1, 0 missed";
        "the clock is read: 25";
        "process 0.0 receives nothing by its deadline";
        "process 0.0 cancels registration 1";
        "process 0.0 returns";
        "quiet" ];
  ]

(* ---- Every interleaving of a send, a timer and a deadline ---- *)

(* The receiver's timer is due at 1 and its deadline at 2; it takes what comes
   until it gives up. *)
let raced () =
  app
    [ class_ "receiver" ~registrations:1; class_ "sender" ]
    "fun take (self, limit) : unit =\n\
     case Process.receiveBy (self, limit) of SOME _ => take (self, limit) | NONE => ()\n\
     fun receiver ((), self : u8 Process.mailbox) =\n\
     (ignore (Process.sendAfter (self, Time.fromMilliseconds 1, 0w1));\n\
     take (self, Time.deadline (Time.fromMilliseconds 2)))\n\
     fun sender () = ignore (Service.send (Services.receiver, 0w2))"

let every_order app ~last_clock =
  let rec extend clock reversed =
    let run = App_run.run app (List.rev reversed) in
    let later =
      if clock < last_clock then extend (clock + 1) (observe (clock + 1) :: reversed) else []
    in
    match run.ending with
    | Quiet _ -> [ run ]
    | Sleeps _ -> later
    | Schedule_ended { ready; due } ->
        List.concat_map (fun process -> extend clock (App_run.Turn { process; supplied = Nothing } :: reversed)) ready
        @ List.concat_map
            (fun ({ owner; token } : App_run.timer) ->
              extend clock (App_run.Fire { process = owner; token } :: reversed))
            due
        @ later
    | Misfit _ | Evaluation_stopped _ -> Alcotest.fail (ending_text run.ending)
  in
  extend 0 []

(* What the receiver must see of one run, told from its events alone: the
   arrivals in their order, and nothing only with none left at the deadline. *)
let check_order (run : App_run.run) =
  let fail () = Alcotest.fail (String.concat "\n" (text_of run)) in
  let follow (clock, arrived) event =
    match (seen event, arrived) with
    | Clock clock, _ -> (clock, arrived)
    | Arrives { bytes; _ }, _ -> (clock, arrived @ [ bytes ])
    | Takes { from_timer; bytes }, first :: rest
      when bytes = first && bytes = if from_timer then "\001" else "\002" ->
        (clock, rest)
    | Gives_up, [] when clock >= 2 -> (clock, arrived)
    | (Takes _ | Gives_up), _ -> fail ()
    | Other, _ -> (clock, arrived)
  in
  ignore (List.fold_left follow (0, []) run.events)

let has text (run : App_run.run) =
  List.exists (fun event -> App_run.describe_event event = text) run.events

let three_ways () =
  let every = every_order (raced ()) ~last_clock:3 in
  List.iter check_order every;
  let some name holds =
    Alcotest.(check bool) name true (List.exists holds every)
  in
  let received = has "process 0.0 receives 02" in
  let ticked = has "process 0.0 receives 01 from timer 1, 0 missed" in
  some "both arrive" (fun run -> received run && ticked run);
  some "the send alone arrives" (fun run -> received run && not (ticked run));
  some "the timer alone arrives" (fun run -> ticked run && not (received run));
  some "nothing arrives" (fun run -> not (received run || ticked run));
  some "a message taken after the deadline" (fun (run : App_run.run) ->
      let late (clock, found) event =
        match seen event with
        | Clock clock -> (clock, found)
        | Takes _ -> (clock, found || clock >= 2)
        | Arrives _ | Gives_up | Other -> (clock, found)
      in
      snd (List.fold_left late (0, false) run.events))

(* ---- A recorded run of time ---- *)

let ticking =
  timed ~registrations:1
    (main "(ignore (Process.sendEvery (self, ms 2, 0w1)); ignore (Process.receive self))")

let ticked_late = [ turn 0; observe 5; fire 1; turn 0; turn 0 ]

let compares_time name ?(app = ticking) ?(choices = ticked_late) ?(edit = Fun.id) expected =
  compares name ~app
    (fun () -> { events = edit (App_run.run (app ()) choices).events; whole = true })
    expected

let with_event number event = List.mapi (fun i old -> if i = number then event else old)
let up_to number = List.filteri (fun i _ -> i < number)

(* Of [replaced_timer], to its end: the receive runs, the peer sends and ends,
   and the later timer fires. *)
let whole_removal =
  replaced_timer_fires
  @ [ turn 0; turn 1; turn 1; observe 2; fire 2; turn 0; turn 0; turn 0 ]

let recorded_times =
  [
    compares_time "the same" "agrees";
    compares_time "a tick lost where two merged"
      ~edit:(with_event 2 (App_run.Fired { process = slot 0; token = 1; count = 1 }))
      "differs at event 2: recorded: timer 1 of process 0.0 fires 1 times; evaluated: timer 1 of \
       process 0.0 fires 2 times";
    compares_time "a missed count that is not told"
      ~edit:
        (with_event 3
           (App_run.Acted
              { process = slot 0; act = Received_from_timer { token = 1; missed = 0; bytes = "\001" } }))
      "differs at event 3: recorded: process 0.0 receives 01 from timer 1, 0 missed; evaluated: \
       process 0.0 receives 01 from timer 1, 1 missed";
    compares_time "a canceled timer's place that a receive removed" ~app:replaced_timer
      ~choices:whole_removal "agrees";
    compares_time "a canceled timer's place whose removal is not told" ~app:replaced_timer
      ~choices:whole_removal
      ~edit:(List.filteri (fun i _ -> i <> List.length replaced_timer_fires))
      "differs at event 10: recorded: process 0.0 receives 05; evaluated: process 0.0 receives \
       02 from timer 2, 0 missed";
    compares_time "a timer that fires early" ~edit:(with_event 1 (App_run.Observed 1))
      "differs at event 2: recorded: timer 1 of process 0.0 fires 2 times; evaluated: the process \
       has no such timer that is due";
    compares_time "quiet with a timer that is due" ~edit:(up_to 2)
      "differs at event 2: recorded: nothing happens again; evaluated: timer 1 of process 0.0 is due";
    compares_time "quiet with a timer to come" ~edit:(up_to 1)
      "differs at event 1: recorded: nothing happens again; evaluated: something happens at 2";
    compares_time "a timeout ahead of the deadline"
      ~app:(timed (main "ignore (Process.receiveBy (self, Time.deadline (ms 3)))"))
      ~choices:[ turn 0; observe 3; turn 0; turn 0 ]
      ~edit:(with_event 1 (App_run.Observed 2))
      "differs at event 2: recorded: process 0.0 receives nothing by its deadline; evaluated: the \
       process waits";
    compares_time "the fault of a registration with no slot, which the evaluator sees"
      ~app:(timed ~registrations:0 (main "ignore (Process.sendAfter (self, ms 3, 0w1))"))
      ~choices:[ turn 0 ] "agrees";
    compares_time "a fault Quota that the evaluator does not see"
      ~edit:(fun events ->
        up_to 1 events @ [ App_run.Acted { process = slot 0; act = Faulted Quota } ])
      "agrees as far as the record goes";
    compares_time "a fault Quota of a registration that has a slot"
      ~edit:(fun _ -> [ App_run.Acted { process = slot 0; act = Faulted Quota } ])
      "differs at event 0: recorded: process 0.0 ends with the fault Quota; evaluated: the process \
       has no such fault from outside";
  ]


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
      ("time", times);
      ( "a send, a timer and a deadline",
        [ Alcotest.test_case "every interleaving" `Quick three_ways ] );
      ("a recorded run of time", recorded_times);
      ("memory", [ Alcotest.test_case "the stacks of waiting processes" `Quick stacks_freed ]);
    ]
