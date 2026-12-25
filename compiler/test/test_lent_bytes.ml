(* The operations of a device that lend memory for one callback, as the
   evaluator runs them: what is lent, how an opening is declined and what a long
   operation came to are the schedule's, and what the driver gets is read off
   the events. *)

(* ---- The devices and the apps ---- *)

let stream =
  "structure = \"Stream\"\n\
   [kind.reader]\n\
   ends = [\"drop\"]\n\
   default_end = \"drop\"\n\
   [kind.reader.operations]\n\
   take = { form = \"take_prefix\", price = 1, errors = { Empty = [], Lost = [\"u32\"] } }\n\
   [kind.writer]\n\
   ends = [\"drain\", \"drop\"]\n\
   default_end = \"drain\"\n\
   [kind.writer.operations]\n\
   send = { form = \"fill\", price = 1, errors = { Busy = [] } }\n"

let i2c =
  "structure = \"I2c\"\n\
   [kind.device]\n\
   ends = [\"cancel\"]\n\
   default_end = \"cancel\"\n\
   [kind.device.operations]\n\
   answer = { form = \"take\", price = 1, errors = { Empty = [], NoAnswer = [], Timeout = [] } }\n\
   exchange = { form = \"fill\", arguments = [\"u8\"], price = 1, errors = { Busy = [] } }\n"

let kinds =
  match Kinds.with_product [ ("stream.toml", stream); ("i2c.toml", i2c) ] with
  | Ok kinds -> kinds
  | Error reason -> failwith reason

let class_of name =
  App_fixture.process_class
    (Printf.sprintf
       "name = \"%s\"\nentry = \"%s\"\nstart = 1\nstack_bytes = 1024\nheap_space_bytes = 1024\n\
        registrations = 2\n"
       name name)

let app ?(classes = [ "main" ]) ?(step_bound = Eval.step_bound) text =
  App_fixture.app ~kinds ~step_bound
    { max_message_bytes = 64; classes = List.map class_of classes;
      devices = App_fixture.no_devices; app = App_fixture.no_table }
    text

(* ---- Schedules ---- *)

let slot slot : Value.address = { slot; generation = 0 }
let turn ?(process = 0) supplied : App_run.choice = Turn { process = slot process; supplied }
let goes = turn Nothing
let lends bytes = turn (Lends bytes)
let room bytes = turn (Lends_room bytes)

(* The case of this number, with the word it carries. *)
let declines case word = turn (Answers (List.map Exact.of_int (case :: word)))
let signal device : App_run.choice = Signal { process = slot 0; device }

let gives name app choices expected =
  Alcotest.test_case name `Quick (fun () ->
      let run = App_run.run app choices in
      Alcotest.(check (list string)) "the run" expected (App_fixture.text_of run))

(* ---- One operation ---- *)

(* A program that does [operation] on the device [d] of [kind] and sends itself
   the number it comes to. *)
let once ?step_bound ~kind operation =
  app ?step_bound
    (Printf.sprintf
       "fun main ({d : %s}, self : int Process.mailbox) =\n\
        let fun tell (n : int) = ignore (Process.send (Process.self self, n))\n\
        in tell (%s) end"
       kind operation)

let told number =
  [ Printf.sprintf "process 0.0 sends %02x 00 00 00 to process 0.0" number;
    "process 0.0 returns"; "quiet" ]

let opens operation arguments how =
  Printf.sprintf "process 0.0 opens operation %d of device 0 with (%s) and is %s" operation
    arguments how

let closes operation how =
  Printf.sprintf "process 0.0 closes operation %d of device 0 and %s" operation how

(* What a stream's take comes to whose callback returns [count]: the count, or
   the number of the case. *)
let take_prefix count =
  once ~kind:"Stream.reader"
    (Printf.sprintf
       "case Stream.take (d, fn input => %s) of\n\
        Ok n => n | Err Stream.Take.Empty => 100 | Err (Stream.Take.Lost n) => 101 + U32.toInt n"
       count)

let took_prefix name ~count ~lent expected =
  gives name (take_prefix count) [ lends lent; goes; goes; goes ] expected

let takes_nothing name ~count =
  gives name (take_prefix count) [ lends "abc"; goes ]
    [ opens 0 "" "lent 61 62 63"; "process 0.0 ends with the fault Bounds"; "quiet" ]

let lent_three = opens 0 "" "lent 61 62 63"

let prefixes =
  [
    took_prefix "a part of what is lent" ~count:"2" ~lent:"abc"
      ([ lent_three; closes 0 "takes 2 bytes" ] @ told 2);
    took_prefix "nothing of it" ~count:"0" ~lent:"abc"
      ([ lent_three; closes 0 "takes 0 bytes" ] @ told 0);
    took_prefix "all of it" ~count:"Bytes.length input" ~lent:"abc"
      ([ lent_three; closes 0 "takes 3 bytes" ] @ told 3);
    took_prefix "the callback reads what is lent" ~count:"U8.toInt (Bytes.sub (input, 1)) - 96"
      ~lent:"abc"
      ([ lent_three; closes 0 "takes 2 bytes" ] @ told 2);
    takes_nothing "a count below zero takes nothing" ~count:"~1";
    takes_nothing "a count above what is lent takes nothing" ~count:"4";
    gives "a driver that lends no bytes" (take_prefix "Bytes.length input")
      [ goes; goes; goes; goes ]
      ([ opens 0 "" "lent no bytes"; closes 0 "takes 0 bytes" ] @ told 0);
    gives "declined without a word" (take_prefix "1") [ declines 1 [ 0 ]; goes; goes ]
      (opens 0 "" "declined (1 0)" :: told 100);
    gives "declined with a word" (take_prefix "1") [ declines 2 [ 7 ]; goes; goes ]
      (opens 0 "" "declined (2 7)" :: told 108);
    gives "two takes, each closed before the next opens"
      (once ~kind:"Stream.reader"
         "case (Stream.take (d, fn _ => 2), Stream.take (d, fn input => Bytes.length input)) of\n\
          (Ok a, Ok b) => 10 * a + b | _ => 0")
      [ lends "abc"; goes; lends "cd"; goes; goes; goes ]
      ([ lent_three; closes 0 "takes 2 bytes"; opens 0 "" "lent 63 64"; closes 0 "takes 2 bytes" ]
      @ told 22);
  ]

let answer ?(callback = "fn _ => 1") () =
  once ~kind:"I2c.device"
    (Printf.sprintf
       "case I2c.answer (d, %s) of Ok n => n\n\
        | Err I2c.Answer.Empty => 100 | Err I2c.Answer.NoAnswer => 101\n\
        | Err I2c.Answer.Timeout => 102"
       callback)

let took_whole name ~callback number =
  gives name (answer ~callback ()) [ lends "abc"; goes; goes; goes ]
    ([ lent_three; closes 0 "takes it whole" ] @ told number)

let answers =
  [
    took_whole "an outcome read in part" ~callback:"fn reply => U8.toInt (Bytes.sub (reply, 0))" 97;
    took_whole "a result that would be no count of a stream's" ~callback:"fn _ => 99" 99;
    gives "a result of another type"
      (once ~kind:"I2c.device"
         "case I2c.answer (d, fn reply =>\n\
          case reply of <<a:u8, rest:bytes>> => SOME (a, Bytes.length rest) | _ => NONE) of\n\
          Ok (SOME (a, n)) => U8.toInt a + n | _ => 0")
      [ lends "abc"; goes; goes; goes ]
      ([ lent_three; closes 0 "takes it whole" ] @ told 99);
    gives "nothing to take" (answer ()) [ declines 1 []; goes; goes ]
      (opens 0 "" "declined (1)" :: told 100);
    gives "no answer" (answer ()) [ declines 2 []; goes; goes ]
      (opens 0 "" "declined (2)" :: told 101);
    gives "a timeout" (answer ()) [ declines 3 []; goes; goes ]
      (opens 0 "" "declined (3)" :: told 102);
    gives "a case that the operation lacks" (answer ()) [ declines 4 []; goes ]
      [ opens 0 "" "declined (4)"; "process 0.0 ends with the fault Unreachable"; "quiet" ];
  ]

(* What an exchange comes to whose callback builds [callback]. *)
let exchange callback =
  once ~kind:"I2c.device"
    (Printf.sprintf
       "case I2c.exchange (d, 0w2, fn w => %s) of Ok () => 0 | Err I2c.Exchange.Busy => 100\n\
        | Err (I2c.Exchange.Callback Buffer.TooLarge) => 101\n\
        | Err (I2c.Exchange.Callback Buffer.Full) => 102"
       callback)

let lent_room = opens 1 "2" "lent room for 3 bytes"

let filled name ~callback sent number =
  gives name (exchange callback) [ room 3; goes; goes; goes ]
    ([ lent_room; closes 1 sent ] @ told number)

let fills =
  [
    filled "what the callback wrote is sent" ~callback:"Buffer.buildInto (w, <<1:u8, 2:u8>>)"
      "sends 01 02" 0;
    filled "two builds" ~callback:
      "case Buffer.buildInto (w, <<1:u8>>) of Ok () => Buffer.buildInto (w, <<2:u16le>>) | e => e"
      "sends 01 02 00" 0;
    filled "a frame of no bytes" ~callback:"Ok ()" "sends no bytes" 0;
    filled "an error of the callback sends nothing" ~callback:
      "case Buffer.buildInto (w, <<1:u8>>) of Ok () => Err Buffer.Full | e => e" "sends nothing"
      102;
    filled "a value above the room" ~callback:"Buffer.buildInto (w, <<1:u32le>>)" "sends nothing"
      101;
    gives "a start that is declined" (exchange "Ok ()") [ declines 1 []; goes; goes ]
      (opens 1 "2" "declined (1)" :: told 100);
    gives "a driver that lends no room" (exchange "Buffer.buildInto (w, <<1:u8>>)")
      [ goes; goes; goes; goes ]
      ([ opens 1 "2" "lent room for 0 bytes"; closes 1 "sends nothing" ] @ told 101);
  ]

let refused name app choice reason =
  gives name app [ choice ] [ "choice 0: " ^ reason ]

let schedules =
  [
    refused "bytes for a fill" (exchange "Ok ()") (lends "a") "not an opening";
    refused "room for a take" (answer ()) (room 1) "not an opening";
    refused "room for a stream's take" (take_prefix "0") (room 1) "not an opening";
    refused "room for less than nothing" (exchange "Ok ()") (room (-1)) "not an opening";
    refused "a success that lends nothing" (answer ()) (declines 0 []) "not a call";
    refused "too many parts" (answer ()) (declines 1 [ 0 ]) "not a call";
    refused "too few parts" (take_prefix "0") (declines 1 []) "not a call";
    refused "a full mailbox" (answer ()) (turn Mailbox_full) "not a send";
    gives "bytes for a close" (answer ()) [ lends "a"; lends "a" ]
      [ opens 0 "" "lent 61"; "choice 1: not an opening" ];
    gives "bytes for a send" (answer ()) [ declines 1 []; lends "a" ]
      [ opens 0 "" "declined (1)"; "choice 1: not an opening" ];
  ]

(* ---- What an open operation lets happen ---- *)

let both callback =
  app
    (Printf.sprintf
       "fun main ({rx : Stream.reader, tx : Stream.writer}, self : int Process.mailbox) =\n\
        let fun tell (n : int) = ignore (Process.send (Process.self self, n))\n\
        in %s end"
       callback)

let twice =
  once ~kind:"Stream.reader"
    "case Stream.take (d, fn _ => case Stream.take (d, fn _ => 1) of\n\
     Err Stream.Take.Empty => 2 | _ => 0) of Ok n => n | Err _ => 0"

let opened =
  [
    gives "one operation inside another, on two devices"
      (both
         "ignore (Stream.send (tx, fn w =>\n\
          case Stream.take (rx, fn input =>\n\
          case Buffer.buildInto (w, <<0:u8, input:bytes>>) of\n\
          Ok () => Bytes.length input | _ => 0)\n\
          of Ok _ => Ok () | Err _ => Err ()))")
      [ room 8; lends "ab"; goes; goes; goes ]
      [ "process 0.0 opens operation 0 of device 1 with () and is lent room for 8 bytes";
        "process 0.0 opens operation 0 of device 0 with () and is lent 61 62";
        "process 0.0 closes operation 0 of device 0 and takes 2 bytes";
        "process 0.0 closes operation 0 of device 1 and sends 00 61 62"; "process 0.0 returns";
        "quiet" ];
    gives "a device that is lent already declines" twice
      [ lends "abc"; declines 1 [ 0 ]; goes; goes; goes ]
      ([ lent_three; opens 0 "" "declined (1 0)"; closes 0 "takes 2 bytes" ] @ told 2);
    gives "a device that is lent already lends nothing" twice [ lends "abc"; lends "abc" ]
      [ lent_three; "choice 1: already lent" ];
    gives "a process ended from outside inside a callback"
      (once ~kind:"Stream.reader"
         "case Stream.take (d, fn _ => (tell 5; 1)) of Ok n => n | Err _ => 0")
      [ lends "abc"; turn (Resource_fault Stack_limit) ]
      [ lent_three; "process 0.0 ends with the fault StackLimit"; "quiet" ];
    gives "a message that a callback sent stays, and its fault takes nothing"
      (once ~kind:"Stream.reader"
         "case Stream.take (d, fn _ => (tell 5; 1 div 0)) of Ok n => n | Err _ => 0")
      [ lends "abc"; goes; goes ]
      [ lent_three; "process 0.0 sends 05 00 00 00 to process 0.0";
        "process 0.0 ends with the fault DivideByZero"; "quiet" ];
    gives "a process ended from outside before its close sends nothing"
      (exchange "Buffer.buildInto (w, <<1:u8>>)")
      [ room 3; turn (Resource_fault Stack_limit) ]
      [ lent_room; "process 0.0 ends with the fault StackLimit"; "quiet" ];
    gives "another process acts while an operation is open"
      (app ~classes:[ "main"; "other" ]
         "fun other ((), self : int Process.mailbox) =\n\
          ignore (Service.send (Services.main, 7))\n\
          fun main ({d : Stream.reader}, self : int Process.mailbox) =\n\
          (ignore (Stream.take (d, fn _ => 1)); ignore (Process.receive self))")
      [ lends "a"; turn ~process:1 Nothing; goes; goes; goes; turn ~process:1 Nothing ]
      [ opens 0 "" "lent 61"; "process 1.0 sends 07 00 00 00 to Services.main";
        closes 0 "takes 1 bytes"; "process 0.0 receives 07 00 00 00"; "process 0.0 returns";
        "process 1.0 returns"; "quiet" ];
  ]

(* ---- What is lent stays in the callback ---- *)

(* A build refuses each of these; the evaluator, handed one, stops before the
   value can be used. *)
let stops name app choice events ending =
  Alcotest.test_case name `Quick (fun () ->
      let run = App_run.run app [ choice; goes ] in
      let described = List.map App_run.describe_event run.events in
      Alcotest.(check (list string)) "the events" events described;
      let ended = App_fixture.ending_text run.ending in
      match Str.search_forward (Str.regexp_string ending) ended 0 with
      | (_ : int) -> ()
      | exception Not_found -> Alcotest.fail ended)

let kept_reader body = once ~kind:"I2c.device" body

let confined =
  [
    stops "the bytes returned"
      (kept_reader "case I2c.answer (d, fn reply => reply) of Ok b => Bytes.length b | Err _ => 0")
      (lends "abc") [ lent_three ]
      "a value of the memory that I2c.device.answer lends";
    stops "a slice of them returned in a tuple"
      (kept_reader
         "case I2c.answer (d, fn reply => (1, Bytes.slice (reply, 0, 1))) of\n\
          Ok (_, b) => Bytes.length b | Err _ => 0")
      (lends "abc") [ lent_three ] "used after its callback returned";
    stops "a closure over them returned"
      (kept_reader
         "case I2c.answer (d, fn reply => fn () => Bytes.length reply) of\n\
          Ok f => f () | Err _ => 0")
      (lends "abc") [ lent_three ] "used after its callback returned";
    stops "the bytes stored in a ref"
      (kept_reader
         "let val kept = ref Bytes.empty in\n\
          case I2c.answer (d, fn reply => (kept := reply; 0)) of _ => Bytes.length (!kept) end")
      (lends "abc") [ lent_three ] "stored into a ref";
    stops "a writer returned in an error"
      (kept_reader
         "case I2c.exchange (d, 0w2, fn w => Err w) of Err (I2c.Exchange.Callback _) => 1 | _ => 0")
      (room 3) [ lent_room ] "a value of the memory that I2c.device.exchange lends";
    gives "a copy leaves the callback"
      (kept_reader
         "case I2c.answer (d, fn reply => Bytes.copyHeap reply) of\n\
          Ok b => Bytes.length b | Err _ => 0")
      [ lends "abc"; goes; goes; goes ]
      ([ lent_three; closes 0 "takes it whole" ] @ told 3);
  ]

(* ---- A long operation ---- *)

(* A sensor read each second, and a report of each reading on a serial line. *)
let sensor =
  "datatype msg = Tick | Answered\n\
   fun registerZero w = Buffer.buildInto (w, <<0:u8>>)\n\
   fun celsius (reply : bytes) = case reply of <<raw:i16be>> => SOME raw | _ => NONE\n\
   fun report (line, code, value) =\n\
   ignore (Stream.send (line, fn w =>\n\
   Buffer.buildInto (w, <<0xA5:u8, code:u8, value:i16be>>)))\n\
   fun run (self, thermo, line) : unit =\n\
   ( case Process.receive self of\n\
   Tick => (case I2c.exchange (thermo, 0w2, registerZero) of\n\
   Ok () => () | Err I2c.Exchange.Busy => () | Err _ => report (line, 0w3, 0))\n\
   | Answered => (case I2c.answer (thermo, celsius) of\n\
   Err I2c.Answer.Empty => ()\n\
   | Ok (SOME raw) => report (line, 0w0, raw)\n\
   | Err I2c.Answer.Timeout => report (line, 0w1, 0)\n\
   | Err I2c.Answer.NoAnswer => report (line, 0w2, 0)\n\
   | Ok NONE => report (line, 0w3, 0))\n\
   ; run (self, thermo, line) )\n\
   fun main ({thermo : I2c.device, line : Stream.writer}, self) =\n\
   ( ignore (Process.sendEvery (self, Time.fromSeconds 1, Tick))\n\
   ; ignore (Process.watch (thermo, self, Answered))\n\
   ; run (self, thermo, line) )"

(* Setting a watch makes it signal, here with no outcome behind it. *)
let started = [ goes; goes; goes; declines 1 [] ]

(* The clock at the second [n], its timer served and its message taken. *)
let tick n : App_run.choice list =
  [ Observe (1000 * n); Fire { process = slot 0; token = 2 }; goes ]

let asked = [ room 4; goes ]
let answered = [ signal 1; goes ]

let tick_events n =
  [ Printf.sprintf "the clock is read: %d" (1000 * n); "timer 2 of process 0.0 fires 1 times";
    "process 0.0 receives 00 from timer 2, 0 missed" ]

let on_bus operation arguments how =
  Printf.sprintf "process 0.0 opens operation %d of device 1 with (%s) and is %s" operation
    arguments how

let start_events =
  [ "process 0.0 registers timer 2, due at 1000"; "process 0.0 watches device 1 by token 3";
    "process 0.0 receives 01 from watch 3"; on_bus 0 "" "declined (1)" ]

let ask_events =
  [ on_bus 1 "2" "lent room for 4 bytes";
    "process 0.0 closes operation 1 of device 1 and sends 00" ]

let answer_events =
  [ "device 1 of process 0.0 signals its watch 3"; "process 0.0 receives 01 from watch 3" ]

let whole_reply how =
  [ on_bus 0 "" how; "process 0.0 closes operation 0 of device 1 and takes it whole" ]

let report_events bytes =
  [ "process 0.0 opens operation 0 of device 0 with () and is lent room for 16 bytes";
    "process 0.0 closes operation 0 of device 0 and sends " ^ bytes ]

let long_operations =
  [
    gives "a reading, a timeout, and a start that finds the last one out"
      (app sensor)
      (List.concat
         [ started; tick 1; asked; answered; [ lends "\x01\x90"; goes; room 16; goes ];
           tick 2; asked; answered; [ declines 3 []; room 16; goes ];
           tick 3; [ declines 1 [] ] ])
      (List.concat
         [ start_events; tick_events 1; ask_events; answer_events;
           whole_reply "lent 01 90";
           report_events "a5 00 01 90"; tick_events 2; ask_events; answer_events;
           [ on_bus 0 "" "declined (3)" ]; report_events "a5 01 00 00"; tick_events 3;
           [ on_bus 1 "2" "declined (1)"; "until 4000, waiting: 0" ] ]);
    gives "a reply of another length, and a line without room"
      (app sensor)
      (List.concat
         [ started; tick 1; asked; answered; [ lends "\x01"; goes; declines 1 [] ] ])
      (List.concat
         [ start_events; tick_events 1; ask_events; answer_events;
           whole_reply "lent 01";
           [ "process 0.0 opens operation 0 of device 0 with () and is declined (1)" ];
           [ "until 2000, waiting: 0" ] ]);
  ]

(* ---- A recorded run ---- *)

(* The verdict on the record of the run of [app] under [choices], with the event
   of the number [at] changed. *)
let compares name app choices ?(at = 0) ?(change = Fun.id) expected =
  Alcotest.test_case name `Quick (fun () ->
      let ({ events; _ } : App_run.run) = App_run.run app choices in
      let change i (event : App_run.event) : App_run.event =
        match event with
        | Acted { process; act } when i = at -> Acted { process; act = change act }
        | Acted _ | Observed _ | Fired _ | Signaled _ -> event
      in
      let verdict = App_run.compare app { events = List.mapi change events; whole = true } in
      Alcotest.(check string) "the verdict" expected (App_run.describe_verdict verdict))

let recorded =
  let take = take_prefix "Bytes.length input" and taken = [ lends "ab"; goes; goes; goes ] in
  let fill = exchange "Buffer.buildInto (w, <<1:u8>>)" and filled = [ room 3; goes; goes; goes ] in
  let opened opening : App_run.act =
    Opened { device = 0; operation = 0; arguments = []; opening }
  in
  let closed commit : App_run.act = Closed { device = 0; operation = 0; commit } in
  [
    compares "a take" take taken "agrees";
    compares "a fill" fill filled "agrees";
    compares "a fill that sent what its callback did not write" fill filled ~at:1
      ~change:(fun _ -> Closed { device = 0; operation = 1; commit = Sent_nothing })
      ("differs at event 1: recorded: " ^ closes 1 "sends nothing" ^ "; evaluated: "
     ^ closes 1 "sends 01");
    compares "room above what any host has" fill filled
      ~change:(fun _ ->
        Opened
          { device = 0; operation = 1; arguments = [ Exact.of_int 2 ];
            opening = Lent (Room max_int) })
      "agrees";
    compares "a device lent twice" twice [ lends "abc"; declines 1 [ 0 ]; goes; goes; goes ] ~at:1
      ~change:(fun _ -> opened (Lent (Bytes "abc")))
      ("differs at event 1: recorded: " ^ lent_three
     ^ "; evaluated: the device has lent its memory already");
    Alcotest.test_case "the evaluator's own bound ahead of an opening" `Quick (fun () ->
        let spins =
          once ~step_bound:100_000 ~kind:"Stream.reader"
            "let fun spin 0 = 0 | spin n = spin (n - 1) in\n\
             case (spin 1000000; Stream.take (d, fn _ => 0)) of Ok n => n | Err _ => 0 end"
        in
        let act = opened (Lent (Bytes "abc")) in
        let events : App_run.event list = [ Acted { process = slot 0; act } ] in
        match App_run.compare spins { events; whole = false } with
        | Undecided _ -> ()
        | (Agrees | Agrees_as_prefix | Differs _) as verdict ->
            Alcotest.fail (App_run.describe_verdict verdict));
    compares "a declined opening" take [ declines 2 [ 7 ]; goes; goes ] "agrees";
    compares "bytes that the program answers otherwise" take taken
      ~change:(fun _ -> opened (Lent (Bytes "abc")))
      ("differs at event 1: recorded: " ^ closes 0 "takes 2 bytes" ^ "; evaluated: "
     ^ closes 0 "takes 3 bytes");
    compares "a close that took another count" take taken ~at:1
      ~change:(fun _ -> closed (Took_prefix 1))
      ("differs at event 1: recorded: " ^ closes 0 "takes 1 bytes" ^ "; evaluated: "
     ^ closes 0 "takes 2 bytes");
    compares "a stream's take closed as an outcome's" take taken ~at:1
      ~change:(fun _ -> closed Took_whole)
      ("differs at event 1: recorded: " ^ closes 0 "takes it whole" ^ "; evaluated: "
     ^ closes 0 "takes 2 bytes");
    compares "an opening that was lent room for a take" take taken
      ~change:(fun _ -> opened (Lent (Room 3)))
      ("differs at event 0: recorded: " ^ opens 0 "" "lent room for 3 bytes"
     ^ "; evaluated: the process begins no operation that is lent so much");
  ]

let () =
  Alcotest.run "lent bytes"
    [
      ("a stream's take", prefixes);
      ("an answer's take", answers);
      ("a fill", fills);
      ("a schedule that does not fit", schedules);
      ("while an operation is open", opened);
      ("confined to the callback", confined);
      ("a long operation", long_operations);
      ("a recorded run", recorded);
    ]
