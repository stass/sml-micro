(* Compiled apps of several processes against the evaluator: each program is
   built, run on the runtime by the app runners (runtime/test/app_runner.c)
   and evaluated under the schedule that each run took.  They must agree on
   every act of every process: the bytes of each message, the outcome of each
   send, what each look-up found, and each process's return or fault.

     app_differential RUNNERS_DIR APPS_DIR WORK_DIR

   The apps of APPS_DIR (runtime/test/apps/), each a source and its manifest, are
   among them.  A program runs under each dispatch strategy, with a collection at every
   collection point, in large and small grants and in single steps, and built
   with choices of the compiler off.  The schedules differ, so what does not
   depend on one is compared between the runs as well.  Then each runner with
   a seeded fault must be caught.  Prints one line per failure and exits 1 if
   there was any. *)

exception Failed of string

let fail fmt = Printf.ksprintf (fun text -> raise (Failed text)) fmt

(* ---- The record of a run ---- *)

(* The classes with a service, in the order of their numbers. *)
let services classes =
  List.filter (fun (stated : Manifest.process_class) -> stated.start = 1) classes

let bytes_of_hex text =
  if text = "-" then Some ""
  else if String.length text mod 2 <> 0 then None
  else
    let byte index = int_of_string_opt ("0x" ^ String.sub text (2 * index) 2) in
    let bytes = List.init (String.length text / 2) byte in
    if List.mem None bytes then None
    else Some (String.of_seq (Seq.map Char.chr (List.to_seq (List.filter_map Fun.id bytes))))

(* An act as the runner printed it, and of a send that found no room the bytes
   of its message, which no act holds. *)
type line = { event : App_run.event; found_no_room : int option }

let act_of_line classes line =
  let bad () = fail "the runner printed: %s" (String.escaped line) in
  let number text = match int_of_string_opt text with Some n -> n | None -> bad () in
  let address slot generation : Value.address =
    { slot = number slot; generation = number generation }
  in
  let service text =
    match List.nth_opt (services classes) (number text) with
    | Some (stated : Manifest.process_class) -> stated.name
    | None -> bad ()
  in
  let sent destination answer =
    let sent : App_run.sent =
      match answer with
      | [ "full"; _ ] -> Refused Full
      | [ "closed" ] -> Refused Closed
      | [ "too_large" ] -> Refused Too_large
      | [ hex ] -> (
          match bytes_of_hex hex with Some bytes -> Delivered bytes | None -> bad ())
      | _ -> bad ()
    in
    App_run.Sent { destination; sent }
  in
  let no_room = function
    | "send" :: act -> (
        match List.rev act with bytes :: "full" :: _ -> Some (number bytes) | _ -> None)
    | _ -> None
  in
  match String.split_on_char ' ' line with
  | slot :: generation :: words ->
      let act =
        match words with
        | "send" :: "process" :: slot :: generation :: answer ->
            sent (To_process (address slot generation)) answer
        | "send" :: "service" :: named :: answer ->
            sent (To_service { class_name = service named }) answer
        | [ "receive"; hex ] -> (
            match bytes_of_hex hex with Some bytes -> App_run.Received bytes | None -> bad ())
        | [ "whereis"; named; "none" ] ->
            Looked_up { class_name = service named; found = None }
        | [ "whereis"; named; "1"; slot; generation ] ->
            Looked_up { class_name = service named; found = Some (address slot generation) }
        | [ "returned" ] -> Returned
        | [ "faulted"; name ] -> (
            match List.find_opt (fun f -> (Isa.fault_info f).name = name) Isa.fault_list with
            | Some fault -> Faulted fault
            | None -> bad ())
        | _ -> bad ()
      in
      { event = Acted { process = address slot generation; act }; found_no_room = no_room words }
  | _ -> bad ()

type record = { lines : line list; whole : bool }

let recording { lines; whole } : App_run.recording =
  { events = List.map (fun { event; _ } -> event) lines; whole }

let record_of classes output =
  match List.rev (String.split_on_char '\n' output) with
  | "" :: last :: lines when last = "quiet" || last = "cut" ->
      { lines = List.rev_map (act_of_line classes) lines; whole = last = "quiet" }
  | _ -> fail "the runner printed: %s" (String.escaped output)

(* ---- One run ---- *)

type run = { runner : string; fuel : int; options : int }

let run_text { runner; fuel; options } = Printf.sprintf "%s %d %d" runner fuel options
let single_step = 1
let whole_grant = 1_000_000

let runs =
  [
    { runner = "app_runner_switch"; fuel = whole_grant; options = 0 };
    { runner = "app_runner_switch"; fuel = 499; options = single_step };
    { runner = "app_runner_goto"; fuel = 1009; options = 0 };
    { runner = "app_runner_tail"; fuel = 211; options = 0 };
    { runner = "app_runner_tail"; fuel = whole_grant; options = single_step };
    { runner = "app_runner_collects"; fuel = whole_grant; options = 0 };
    { runner = "app_runner_collects"; fuel = 307; options = 0 };
  ]

(* The grants of which some end before each step of ping-pong: from the cost of
   its dearest step on. *)
let every_grant =
  List.init 64 (fun more ->
      { runner = "app_runner_switch"; fuel = 9 + more; options = 0 })

let image_file work_dir image =
  let path = Filename.concat work_dir "app.img" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel image);
  path

let recorded ~runners ~image classes ({ runner; fuel; options } : run) =
  match
    Spawn.run
      ~program:(Filename.concat runners runner)
      ~arguments:[ image; string_of_int fuel; string_of_int options ]
      ~environment:[] ~output_limit:4_000_000 ~seconds:60.
  with
  | Ok { ending = Exited 0; output; truncated = false } -> record_of classes output
  | Ok { ending = Timed_out; _ } -> fail "the runner did not end"
  | Ok { ending = Exited _ | Signaled _; output; _ } ->
      fail "the runner failed: %s" (String.escaped output)
  | Error reason -> fail "the runner cannot start: %s" reason

(* ---- What must hold of a record ---- *)

(* The bytes of each slot's ring.  Slots are numbered through the classes that
   start processes, in order. *)
let rings classes =
  List.concat_map
    (fun (stated : Manifest.process_class) ->
      List.init stated.start (fun _ -> Option.value stated.mailbox_bytes ~default:0))
    classes

let record_bytes message = Image.record_framing_bytes + ((message + 3) / 4 * 4)

(* The evaluator takes a full mailbox as the runtime says it.  Here a message
   that entered had room, and one refused for want of room had none. *)
let mailboxes_hold ({ classes; _ } : App_programs.t) lines =
  let rings = Array.of_list (rings classes) in
  let queues = Array.map (fun _ -> Queue.create ()) rings in
  let slot_of : App_run.destination -> int = function
    | To_process { slot; _ } -> slot
    | To_service { class_name } ->
        let rec from slot = function
          | (stated : Manifest.process_class) :: rest ->
              if stated.name = class_name then slot else from (slot + stated.start) rest
          | [] -> fail "no class %s" class_name
        in
        from 0 classes
  in
  let used slot = Queue.fold (fun sum bytes -> sum + bytes) 0 queues.(slot) in
  let step index (process : Value.address) (act : App_run.act) found_no_room =
    match act with
    | Sent { destination; sent = Delivered message } ->
        let slot = slot_of destination in
        Queue.add (record_bytes (String.length message)) queues.(slot);
        if used slot > rings.(slot) then fail "event %d enters a mailbox with no room" index
    | Sent { destination; sent = Refused Full } ->
        let slot = slot_of destination in
        let bytes = record_bytes (Option.value found_no_room ~default:0) in
        if used slot + bytes <= rings.(slot) then
          fail "event %d is refused a mailbox with room" index
    | Received _ -> ignore (Queue.pop queues.(process.slot))
    | Received_from_timer _ | Gave_up | Removed_marker | Made_instant _ | Registered _ | Canceled _ ->
        fail "event %d is of time, which no compiled program has" index
    | Returned | Faulted _ -> Queue.clear queues.(process.slot)
    | Sent { sent = Refused (Closed | Too_large); _ } | Looked_up _ -> ()
  in
  List.iteri
    (fun index { event; found_no_room } ->
      match event with
      | Acted { process; act } -> step index process act found_no_room
      | Observed _ | Fired _ -> fail "event %d is of time, which no compiled program has" index)
    lines

let acts_of slot (events : App_run.event list) =
  List.filter
    (function
      | App_run.Acted { process; _ } | Fired { process; _ } -> process.slot = slot
      | Observed _ -> false)
    events

(* ---- One program ---- *)

(* The compiler's choice, and two builds without what moves or removes calls
   and closures around the messages. *)
let builds =
  [
    ("chosen", Driver.chosen);
    ("kept", { Driver.chosen with closures = Keep_closures; calls = Keep_calls });
    ( "moves",
      { Driver.chosen with coalescing = Keep_moves; branches = Compare_then_branch;
        field_loads = Keep_loads } );
  ]

let manifest ({ limit; classes; _ } : App_programs.t) : Manifest.t =
  { max_message_bytes = limit; classes }

type built = Image of string | Not_built of string

let build options (program : App_programs.t) =
  match Driver.app options ~manifest:(manifest program) ~path:"p.sml" program.text with
  | Error (Refused texts) -> Not_built (String.concat "; " texts)
  | Error (Internal text) -> fail "internal error: %s" text
  | Ok built -> (
      match Driver.image built with
      | Ok image -> Image image
      | Error (Refused texts) -> Not_built (String.concat "; " texts)
      | Error (Internal text) -> fail "internal error: %s" text)

let evaluated program =
  App_fixture.app ~step_bound:Eval.step_bound (manifest program) program.App_programs.text

(* Fails unless the evaluator agrees with the whole record and the mailboxes
   had room as it says. *)
let judged program app record =
  (match App_run.compare app (recording record) with
  | Agrees -> ()
  | (Agrees_as_prefix | Differs _ | Undecided _) as verdict ->
      fail "%s" (App_run.describe_verdict verdict));
  mailboxes_hold program record.lines

(* What a program did over all its runs. *)
type tally = { mutable runs : int; mutable events : int; mutable said : string list }

let run_program ?(runs = runs) ~runners ~work_dir ~builds tally (program : App_programs.t) =
  let app = lazy (evaluated program) in
  let first = ref None in
  let check image run =
    let record = recorded ~runners ~image program.classes run in
    let events = (recording record).events in
    judged program (Lazy.force app) record;
    let settled = List.map (fun slot -> acts_of slot events) program.settled in
    (match !first with
    | None -> first := Some settled
    | Some others -> if others <> settled then fail "a settled process acts otherwise");
    tally.runs <- tally.runs + 1;
    tally.events <- tally.events + List.length events;
    tally.said <- List.map App_run.describe_event events @ tally.said
  in
  List.iter
    (fun (name, options) ->
      match build options program with
      | Not_built text -> fail "%s: not built: %s" name text
      | Image bytes ->
          let image = image_file work_dir bytes in
          List.iter
            (fun run ->
              try check image run
              with Failed text -> fail "%s, %s: %s" name (run_text run) text)
            runs)
    builds

let contains ~part text =
  let length = String.length part in
  let rec from at =
    at + length <= String.length text && (String.sub text at length = part || from (at + 1))
  in
  from 0

let says tally part = List.exists (contains ~part) tally.said

(* ---- The seeded faults ---- *)

let seeds =
  [ "outcomes_exchanged"; "fields_exchanged"; "no_wake"; "origin_over_message";
    "exact_refused" ]

(* The first program whose comparison finds the runner's fault, and what it
   finds.  One that the fault keeps from its end says nothing. *)
let caught ~runners ~work_dir seed programs =
  let run = { runner = "app_runner_seed_" ^ seed; fuel = whole_grant; options = 0 } in
  List.find_map
    (fun (program : App_programs.t) ->
      match build Driver.chosen program with
      | Not_built _ -> None
      | Image bytes -> (
          let image = image_file work_dir bytes in
          match recorded ~runners ~image program.classes run with
          | exception Failed _ -> None
          | { whole = false; _ } -> None
          | record -> (
              match judged program (evaluated program) record with
              | () -> None
              | exception Failed text -> Some (program.name ^ ": " ^ text))))
    programs

(* ---- All ---- *)

(* The apps of runtime/test/apps/, each a source and its manifest. *)
let of_directory directory =
  let read name = In_channel.with_open_bin (Filename.concat directory name) In_channel.input_all in
  let program source =
    let name = Filename.chop_suffix source ".sml" in
    match Manifest.read (read (name ^ ".toml")) with
    | Error text -> fail "%s.toml: %s" name text
    | Ok { max_message_bytes = limit; classes } ->
        { App_programs.name; limit; classes; text = read source; settled = []; shows = [] }
  in
  let sources =
    Sys.readdir directory |> Array.to_list
    |> List.filter (fun name -> Filename.check_suffix name ".sml")
  in
  if sources = [] then fail "no app in %s" directory;
  List.map program (List.sort String.compare sources)

let seed = 8606
let generated_programs = 120

(* A type past a bound of a message is refused by the build, for that reason
   alone; most programs must be built and exchange a message. *)
let past_bound text = List.exists (fun part -> contains ~part text)
    [ "a message at most"; "a message has at most"; "a message takes at most"; "a message to at most";
      "more than the message limit"; "more than the 12 an element holds" ]

let least_exchanging = generated_programs * 6 / 10

let () =
  let runners = Sys.argv.(1) and directory = Sys.argv.(2) and work_dir = Sys.argv.(3) in
  let failures = ref 0 in
  let failed name text =
    incr failures;
    Printf.printf "app_differential: %s: %s\n%!" name text
  in
  let total = { runs = 0; events = 0; said = [] } in
  let written = App_programs.written @ App_programs.kinds @ of_directory directory in
  List.iter
    (fun (program : App_programs.t) ->
      let tally = { runs = 0; events = 0; said = [] } in
      try
        run_program ~runners ~work_dir ~builds tally program;
        List.iter
          (fun part -> if not (says tally part) then fail "no run says %s" part)
          program.shows;
        total.runs <- total.runs + tally.runs;
        total.events <- total.events + tally.events
      with Failed text -> failed program.name text)
    written;
  (try
     let tally = { runs = 0; events = 0; said = [] } in
     run_program ~runs:every_grant ~runners ~work_dir ~builds:[ List.hd builds ]
       tally App_programs.ping_pong
   with Failed text -> failed "ping-pong under every grant" text);
  let state = Random.State.make [| seed |] in
  let built = ref 0 and refused = ref 0 and exchanging = ref 0 in
  for number = 1 to generated_programs do
    let program = App_gen.generate state (Printf.sprintf "generated %d" number) in
    let tally = { runs = 0; events = 0; said = [] } in
    try
      match build Driver.chosen program with
      | Not_built text when past_bound text -> incr refused
      | Not_built text -> fail "not built: %s" text
      | Image _ ->
          run_program ~runners ~work_dir ~builds:[ List.hd builds ] tally program;
          incr built;
          if says tally "receives" then incr exchanging;
          total.runs <- total.runs + tally.runs;
          total.events <- total.events + tally.events
    with Failed text -> failed (program.name ^ "\n" ^ program.text) text
  done;
  if !exchanging < least_exchanging then
    failed "generated programs"
      (Printf.sprintf "%d of %d exchange a message" !exchanging generated_programs);
  List.iter
    (fun seed ->
      match caught ~runners ~work_dir seed written with
      | Some what -> Printf.printf "app_differential: seed %s caught by %s\n" seed what
      | None -> failed ("seed " ^ seed) "not caught"
      | exception Failed text -> failed ("seed " ^ seed) text)
    seeds;
  Printf.printf
    "app_differential: %d written programs; %d generated, of which %d exchange a message, and %d \
     past a bound; %d runs, %d acts compared\n"
    (List.length written) !built !exchanging !refused total.runs total.events;
  exit (if !failures = 0 then 0 else 1)
