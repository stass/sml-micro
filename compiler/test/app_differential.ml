(* Compiled apps of several processes against the evaluator: each program is
   built, run on the runtime by the app runners (runtime/test/app_runner.c)
   and evaluated under the schedule that each run took.  They must agree on
   every act of every process: the bytes of each message, the outcome of each
   send, what each look-up found, and each process's return or fault.

     app_differential RUNNERS_DIR APPS_DIR DEVICE_APPS_DIR NOTE WORK_DIR

   The apps of APPS_DIR (runtime/test/apps/), each a source and its manifest, are
   among them, and those of DEVICE_APPS_DIR (runtime/test/device_apps/), which
   take a device: the runners here have a driver for it, and the boards' test
   firmware, which holds each app of APPS_DIR, has none.  So are the programs
   that NOTE, a note for programmers, shows
   (App_programs.of_note).  A program runs under each dispatch strategy, with
   a collection at every collection point, in large and small grants and in
   single steps, and built with choices of the compiler off.  The schedules
   differ, so what does not depend on one is compared between the runs as
   well.  Then each runner with a seeded fault must be caught.  Prints one line
   per failure and exits 1 if there was any. *)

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
  (* Up to the greatest u64. *)
  let unsigned text =
    match Int64.of_string_opt ("0u" ^ text) with
    | Some bits -> Exact.of_unsigned_int64 bits
    | None -> bad ()
  in
  (* A number of a signed type, or up to the greatest u64. *)
  let integer text =
    if String.starts_with ~prefix:"-" text then Exact.of_int (number text) else unsigned text
  in
  let address slot generation : Value.address =
    { slot = number slot; generation = number generation }
  in
  let service text =
    match List.nth_opt (services classes) (number text) with
    | Some (stated : Manifest.process_class) -> stated.name
    | None -> bad ()
  in
  let sent : _ -> App_run.sent = function
    | [ "full"; _ ] -> Refused Full
    | [ "closed" ] -> Refused Closed
    | [ "too_large" ] -> Refused Too_large
    | [ hex ] -> (match bytes_of_hex hex with Some bytes -> Delivered bytes | None -> bad ())
    | _ -> bad ()
  in
  let sent_to destination answer = App_run.Sent { destination; sent = sent answer } in
  let no_room = function
    | "send" :: act -> (
        match List.rev act with bytes :: "full" :: _ -> Some (number bytes) | _ -> None)
    | _ -> None
  in
  match String.split_on_char ' ' line with
  | [ "clock"; value ] -> { event = Observed (number value); found_no_room = None }
  | [ "fired"; slot; generation; token; count ] ->
      { event =
          Fired
            { process = address slot generation; token = number token; count = number count };
        found_no_room = None }
  | [ "signaled"; slot; generation; device; token ] ->
      { event =
          Signaled
            { process = address slot generation; device = number device; token = number token };
        found_no_room = None }
  | slot :: generation :: words ->
      let act =
        match words with
        | "send" :: "process" :: slot :: generation :: answer ->
            sent_to (To_process (address slot generation)) answer
        | "send" :: "service" :: named :: answer ->
            sent_to (To_service { class_name = service named }) answer
        | [ "receive"; hex ] -> (
            match bytes_of_hex hex with Some bytes -> App_run.Received bytes | None -> bad ())
        | [ "tick"; token; missed; hex ] -> (
            match bytes_of_hex hex with
            | Some bytes ->
                Received_from_timer { token = number token; missed = number missed; bytes }
            | None -> bad ())
        | [ "expected"; target; serial; token ] ->
            Expected
              { target = { target = number target; serial = number serial }; token = number token }
        | "reply" :: target :: serial :: answer ->
            Replied
              { target = { target = number target; serial = number serial }; sent = sent answer }
        | [ "answer"; token; hex ] -> (
            match bytes_of_hex hex with
            | Some bytes -> Received_answer { token = number token; bytes }
            | None -> bad ())
        | [ "signal"; token; hex ] -> (
            match bytes_of_hex hex with
            | Some bytes -> Received_signal { token = number token; bytes }
            | None -> bad ())
        | [ "removed" ] -> Removed_marker
        | [ "registered"; token; due ] ->
            Registered { token = number token; due = number due }
        | [ "watched"; device; token ] ->
            Watched { device = number device; token = number token }
        | [ "canceled"; token ] -> Canceled (number token)
        | [ "gave_up" ] -> Gave_up
        | [ "slept" ] -> Slept
        | "called" :: device :: operation :: crossed ->
            let rec split arguments = function
              | "=" :: answers -> (List.rev arguments, answers)
              | argument :: rest -> split (argument :: arguments) rest
              | [] -> bad ()
            in
            let arguments, answers = split [] crossed in
            let numbers = List.map integer in
            Called
              { device = number device; operation = number operation;
                arguments = numbers arguments; answers = numbers answers }
        | [ "instant"; ticks ] -> Made_instant (number ticks)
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

(* [pace] is the ticks that each reading of the clock moves it on by. *)
type run = { runner : string; fuel : int; options : int; pace : int }

let run_text { runner; fuel; options; pace } =
  Printf.sprintf "%s %d %d %d" runner fuel options pace
let single_step = 1
let whole_grant = 1_000_000

let runs =
  [
    { runner = "app_runner_switch"; fuel = whole_grant; options = 0; pace = 0 };
    { runner = "app_runner_switch"; fuel = 499; options = single_step; pace = 0 };
    { runner = "app_runner_goto"; fuel = 1009; options = 0; pace = 0 };
    { runner = "app_runner_tail"; fuel = 211; options = 0; pace = 0 };
    { runner = "app_runner_tail"; fuel = whole_grant; options = single_step; pace = 0 };
    { runner = "app_runner_collects"; fuel = whole_grant; options = 0; pace = 0 };
    { runner = "app_runner_collects"; fuel = 307; options = 0; pace = 0 };
  ]

(* What a program that reads the clock runs under too: the clock moves while the
   processes run, so that a deadline comes at each point of their work. *)
let paced_runs =
  List.concat_map
    (fun pace ->
      List.map
        (fun fuel -> { runner = "app_runner_switch"; fuel; options = 0; pace })
        [ 17; 29; 43; 67; 101; 151 ])
    [ 1; 2; 5 ]
  @ [
      { runner = "app_runner_goto"; fuel = 37; options = 0; pace = 1 };
      { runner = "app_runner_tail"; fuel = 53; options = single_step; pace = 1 };
      { runner = "app_runner_collects"; fuel = 41; options = 0; pace = 1 };
      { runner = "app_runner_collects"; fuel = 97; options = 0; pace = 3 };
    ]

(* The grants of which some end before each step of a short program: from the
   cost of its dearest step on. *)
let every_grant =
  List.init 64 (fun more ->
      { runner = "app_runner_switch"; fuel = 12 + more; options = 0; pace = 0 })

let image_file work_dir image =
  let path = Filename.concat work_dir "app.img" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel image);
  path

let recorded ~runners ~image classes ({ runner; fuel; options; pace } : run) =
  match
    Spawn.run
      ~program:(Filename.concat runners runner)
      ~arguments:[ image; string_of_int fuel; string_of_int options; string_of_int pace ]
      ~environment:[] ~output_limit:4_000_000 ~seconds:60.
  with
  | Ok { ending = Exited 0; output; truncated = false } -> record_of classes output
  | Ok { ending = Timed_out; _ } -> fail "the runner did not end"
  | Ok { ending = Exited _ | Signaled _; output; _ } ->
      fail "the runner failed: %s" (String.escaped output)
  | Error reason -> fail "the runner cannot start: %s" reason

(* ---- What must hold of a record ---- *)

(* The bytes of each slot's ring for messages, without those set aside for the
   markers of its registrations.  Slots are numbered through the classes that
   start processes, in order. *)
let rings classes =
  List.concat_map
    (fun (stated : Manifest.process_class) ->
      let aside = Image.marker_bytes * Option.value stated.registrations ~default:0 in
      List.init stated.start (fun _ -> Option.value stated.mailbox_bytes ~default:0 - aside))
    classes

let record_bytes message = Image.record_framing_bytes + ((message + 3) / 4 * 4)

(* The evaluator takes a full mailbox as the runtime says it.  Here a message
   that entered had room, and one refused for want of room had none. *)
let mailboxes_hold ({ manifest = { classes; _ }; _ } : App_programs.t) lines =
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
    | Returned | Faulted _ -> Queue.clear queues.(process.slot)
    | Sent { sent = Refused (Closed | Too_large); _ } | Looked_up _ | Gave_up | Slept | Called _
    | Opened _ | Closed _ | Made_instant _
    | Received_from_timer _ | Received_answer _ | Received_signal _ | Watched _ | Expected _ | Replied _ | Removed_marker
    | Registered _ | Canceled _ ->
        ()
  in
  List.iteri
    (fun index { event; found_no_room } ->
      match event with
      | Acted { process; act } -> step index process act found_no_room
      | Observed _ | Fired _ | Signaled _ -> ())
    lines

let acts_of slot (events : App_run.event list) =
  List.filter
    (function
      | App_run.Acted { process; _ } | Fired { process; _ } | Signaled { process; _ } ->
          process.slot = slot
      | Observed _ -> false)
    events

(* What became of each answer that the process of slot 0 waited for with a
   deadline, in a program where other processes send it one answer at a time, to
   its address, and that makes the instant of each wait before it asks: the
   orders of the answer's arrival, the deadline and the turn that looks. *)
let orders (events : App_run.event list) =
  let acted (clock, limit, arrived, said) slot (act : App_run.act) =
    match act with
    | Made_instant limit when slot = 0 -> (clock, limit, arrived, said)
    | Sent { destination = To_process { slot = 0; _ }; sent = Delivered _ } ->
        (clock, limit, Some clock, said)
    | Gave_up when slot = 0 -> (clock, limit, arrived, "no answer by the deadline" :: said)
    | Received _ when slot = 0 ->
        let order arrived =
          if arrived >= limit then "an answer after the deadline, before the turn"
          else if clock >= limit then "an answer in time, taken after the deadline"
          else "an answer in time"
        in
        (clock, limit, None, Option.to_list (Option.map order arrived) @ said)
    | Called _ | Opened _ | Closed _ | Made_instant _ | Slept | Gave_up | Received _
    | Sent { destination = To_process _ | To_service _; sent = Delivered _ | Refused _ }
    | Received_from_timer _ | Received_answer _ | Received_signal _ | Watched _ | Expected _ | Replied _ | Removed_marker
    | Registered _ | Canceled _ | Looked_up _ | Returned | Faulted _ ->
        (clock, limit, arrived, said)
  in
  let step ((_, limit, arrived, said) as state) (event : App_run.event) =
    match event with
    | Observed clock -> (clock, limit, arrived, said)
    | Acted { process; act } -> acted state process.slot act
    | Fired _ | Signaled _ -> state
  in
  let _, _, _, said = List.fold_left step (0, 0, None, []) events in
  said

(* ---- One program ---- *)

(* The compiler's choice, and two builds without what moves or removes calls
   and closures around the messages. *)
let builds =
  [
    ("chosen", Driver.chosen);
    ("kept", { Driver.chosen with closures = Keep_closures; calls = Keep_calls; first_tests = Test_in_callee });
    ( "moves",
      { Driver.chosen with coalescing = Keep_moves; branches = Compare_then_branch;
        constructions = Build_each;
        sinking = Keep_places;
        loop_constants = Load_at_uses } );
  ]

(* For a program that reads the clock: the two other orders of a function's
   blocks, one of which has the arm of a message elsewhere. *)
let orders_of_blocks =
  [
    ("chained", { Driver.chosen with order = Chained });
    ("in SSA order", { Driver.chosen with order = Ssa_order; branches = Compare_then_branch });
  ]

type built = Image of string | Not_built of string

let build options (program : App_programs.t) =
  match Driver.app options ~kinds:App_fixture.kinds ~manifest:program.manifest ~path:"p.sml" program.text with
  | Error (Refused texts) -> Not_built (String.concat "; " texts)
  | Error (Internal text) -> fail "internal error: %s" text
  | Ok built -> (
      match Driver.image built with
      | Ok image -> Image image
      | Error (Refused texts) -> Not_built (String.concat "; " texts)
      | Error (Internal text) -> fail "internal error: %s" text)

let evaluated program =
  App_fixture.app ~step_bound:Eval.step_bound program.App_programs.manifest program.App_programs.text

(* Fails unless the evaluator agrees with the whole record and the mailboxes
   had room as it says. *)
let judged program app record =
  (match App_run.compare app (recording record) with
  | Agrees -> ()
  | (Agrees_as_prefix | Differs _ | Undecided _) as verdict ->
      fail "%s" (App_run.describe_verdict verdict));
  mailboxes_hold program record.lines

let contains ~part text =
  let length = String.length part in
  let rec from at =
    at + length <= String.length text && (String.sub text at length = part || from (at + 1))
  in
  from 0

(* What a program did over all its runs. *)
type tally = { mutable runs : int; mutable events : int; mutable said : string list }

let reads_the_clock (program : App_programs.t) = contains ~part:"Time." program.text

let run_program ?runs:stated ~runners ~work_dir ~builds tally (program : App_programs.t) =
  let runs =
    match stated with
    | Some runs -> runs
    | None -> if reads_the_clock program then runs @ paced_runs else runs
  in
  let app = lazy (evaluated program) in
  let first = ref None in
  let check image run =
    let record = recorded ~runners ~image program.manifest.classes run in
    let events = (recording record).events in
    judged program (Lazy.force app) record;
    let settled = List.map (fun slot -> acts_of slot events) program.settled in
    (match !first with
    | None -> first := Some settled
    | Some others -> if others <> settled then fail "a settled process acts otherwise");
    tally.runs <- tally.runs + 1;
    tally.events <- tally.events + List.length events;
    tally.said <-
      List.map App_run.describe_event events
      @ (if reads_the_clock program then orders events else [])
      @ tally.said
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

let says tally part = List.exists (contains ~part) tally.said

(* ---- The seeded faults ---- *)

let seeds =
  [ "outcomes_exchanged"; "fields_exchanged"; "no_wake"; "origin_over_message";
    "origin_parts_exchanged";
    "exact_refused"; "outcome_unwritten"; "token_kept"; "firing_lost"; "canceled_live";
    "timeout_leaves_target"; "any_serial"; "watch_owes_nothing" ]

(* The first program whose comparison finds the runner's fault, and what it
   finds.  One that the fault keeps from its end says nothing. *)
let caught ~runners ~work_dir seed programs =
  let runner = "app_runner_seed_" ^ seed in
  let still = { runner; fuel = whole_grant; options = 0; pace = 0 } in
  let paced = List.map (fun run -> { run with runner }) paced_runs in
  let differs (program : App_programs.t) image run =
    match recorded ~runners ~image program.manifest.classes run with
    | exception Failed _ -> None
    | { whole = false; _ } -> None
    | record -> (
        match judged program (evaluated program) record with
        | () -> None
        | exception Failed text -> Some (program.name ^ ": " ^ text))
  in
  List.find_map
    (fun (program : App_programs.t) ->
      match build Driver.chosen program with
      | Not_built _ -> None
      | Image bytes ->
          let image = image_file work_dir bytes in
          List.find_map (differs program image)
            (still :: (if reads_the_clock program then paced else [])))
    programs

(* ---- All ---- *)

let read_file path = In_channel.with_open_bin path In_channel.input_all

(* The apps of a directory, each a source and its manifest.  One that finds
   a wrong value ends with a fault, on the evaluator too where the fault is of
   the stages they share, so a process of each must return. *)
let of_directory directory =
  let read name = read_file (Filename.concat directory name) in
  let program source =
    let name = Filename.chop_suffix source ".sml" in
    match Manifest.read ~path:(name ^ ".toml") (read (name ^ ".toml")) with
    | Error text -> fail "%s" text
    | Ok manifest ->
        { App_programs.name; manifest; text = read source; settled = [];
          shows = [ "returns" ] }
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
  let runners = Sys.argv.(1) and note = Sys.argv.(4) in
  let directories = [ Sys.argv.(2); Sys.argv.(3) ] and work_dir = Sys.argv.(5) in
  let failures = ref 0 in
  let failed name text =
    incr failures;
    Printf.printf "app_differential: %s: %s\n%!" name text
  in
  let total = { runs = 0; events = 0; said = [] } in
  let written =
    App_programs.written @ App_programs.timed @ App_programs.timers
    @ App_programs.origins @ App_programs.replies @ App_programs.kinds
    @ App_programs.of_note (read_file note) @ List.concat_map of_directory directories
  in
  List.iter
    (fun (program : App_programs.t) ->
      let tally = { runs = 0; events = 0; said = [] } in
      try
        run_program ~runners ~work_dir ~builds tally program;
        if reads_the_clock program then
          run_program ~runs:paced_runs ~runners ~work_dir ~builds:orders_of_blocks tally program;
        List.iter
          (fun part -> if not (says tally part) then fail "no run says %s" part)
          program.shows;
        total.runs <- total.runs + tally.runs;
        total.events <- total.events + tally.events
      with Failed text -> failed program.name text)
    written;
  List.iter
    (fun (program : App_programs.t) ->
      try
        let tally = { runs = 0; events = 0; said = [] } in
        run_program ~runs:every_grant ~runners ~work_dir ~builds:[ List.hd builds ] tally program
      with Failed text -> failed (program.name ^ " under every grant") text)
    [ App_programs.ping_pong; App_programs.answers_of_two ];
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
