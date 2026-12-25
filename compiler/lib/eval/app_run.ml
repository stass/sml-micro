(* App_run: the processes of an app under a schedule; app_run.mli states the
   contract.

   [step] is the one transition: a state and a choice give the event and the
   state after it, or why there is none.  [run] and [compare] are the two loops
   over it, one along a schedule and one along a record.  A state is a value,
   but for the evaluations that wait in it, each of which goes on once or is
   abandoned, so both start from [first], go forward only, and abandon what
   still waits in their last state.

   Read next: Eval (one process), Message_codec (the bytes in a mailbox). *)

module Slots = Map.Make (Int)

type process_class = {
  name : string;
  entry : Process_entry.t;
  start : int;
  slots : int;
  registrations : int;
}

type t = {
  outcome : Eval.outcome;
  codec : Message_codec.t;
  starts : Eval.start list;  (** the processes the app starts with, by slot *)
  services : (string * Value.address) list;  (** the process of each service *)
  registrations : (int * int) list;  (** of the class of each process, by slot *)
  stride : int;
      (** the numbers that one process slot has in the word of a reply address:
          the registration slots of the class with the most, or 1 *)
  message_limit : int;
  tick_hz : int;
  step_bound : int;
}

let messages_of { name; entry; _ } =
  match entry.form with
  | Process { message; devices = _ } -> Some message
  | Unit_function -> None
  | Other_type -> invalid_arg ("App_run.app: no process starts at the entry of class " ^ name)

(* How many devices the process of a class is handed, if its entry takes any. *)
let devices_of { entry; _ } =
  match entry.form with
  | Process { devices = _ :: _ as devices; message = _ } -> Some (List.length devices)
  | Process { devices = []; message = _ } | Unit_function | Other_type -> None

(* The first process of a slot. *)
let first_of slot : Value.address = { slot; generation = 0 }

(* Each class with its first slot: the slots of the started classes come first,
   then those of the spawned ones, each in the order of the classes. *)
let with_first_slots classes =
  let check process_class =
    if process_class.start > process_class.slots then
      invalid_arg ("App_run.app: too few slots for class " ^ process_class.name)
  in
  List.iter check classes;
  let slots_of = List.fold_left (fun sum { slots; _ } -> sum + slots) 0 in
  let is_started { start; _ } = start > 0 in
  let rec place ~started ~spawned = function
    | [] -> []
    | process_class :: rest when is_started process_class ->
      (process_class, started) :: place ~started:(started + process_class.slots) ~spawned rest
    | process_class :: rest ->
      (process_class, spawned) :: place ~started ~spawned:(spawned + process_class.slots) rest
  in
  place ~started:0 ~spawned:(slots_of (List.filter is_started classes)) classes

let app program classes ~number ~message_limit ~tick_hz ~step_bound =
  let outcome = Eval.program ~step_bound program in
  let placed = with_first_slots classes in
  let services =
    List.filter_map
      (fun ({ name; start; _ }, first) ->
        if start = 1 then Some (name, first_of first) else None)
      placed
  in
  let codec = Message_codec.of_program program ~services:(List.map fst services) in
  let starts_of (process_class, first) =
    let messages = messages_of process_class in
    List.init process_class.start (fun i : Eval.start ->
        { app = number;
          codec;
          entry = process_class.entry.var;
          address = first_of (first + i);
          devices = devices_of process_class;
          messages })
  in
  let starts = List.concat_map starts_of placed in
  let registrations =
    List.concat_map
      (fun ({ start; registrations; _ }, first) ->
        List.init start (fun i -> (first + i, registrations)))
      placed
  in
  let stride =
    List.fold_left
      (fun most ({ registrations; _ } : process_class) -> max most registrations)
      1 classes
  in
  match outcome.stopped with
  | Some stopped -> Error stopped
  | None ->
      Ok
        { outcome; codec; starts; services; registrations; stride; message_limit; tick_hz;
          step_bound }

(* ---- Acts ---- *)

type destination = Eval_types.destination
type sent = Delivered of string | Refused of Eval_types.refusal

type act =
  | Sent of { destination : destination; sent : sent }
  | Received of string
  | Received_from_timer of { token : Mailbox.token; missed : int; bytes : string }
  | Expected of { target : Value.reply_address; token : Mailbox.token }
  | Replied of { target : Value.reply_address; sent : sent }
  | Received_answer of { token : Mailbox.token; bytes : string }
  | Received_signal of { token : Mailbox.token; bytes : string }
  | Gave_up
  | Removed_marker
  | Made_instant of Logical_time.ticks
  | Slept
  | Called of { device : int; operation : int; arguments : Exact.t list; answers : Exact.t list }
  | Opened of {
      device : int;
      operation : int;
      arguments : Exact.t list;
      opening : Eval_types.opening;
    }
  | Closed of { device : int; operation : int; commit : Eval_types.commit }
  | Registered of { token : Mailbox.token; due : Logical_time.ticks }
  | Watched of { device : int; token : Mailbox.token }
  | Canceled of Mailbox.token
  | Looked_up of { class_name : string; found : Value.address option }
  | Returned
  | Faulted of Eval_types.fault

type event =
  | Acted of { process : Value.address; act : act }
  | Observed of Logical_time.ticks
  | Fired of { process : Value.address; token : Mailbox.token; count : int }
  | Signaled of { process : Value.address; device : int; token : Mailbox.token }

type supplied =
  | Nothing
  | Answers of Exact.t list
  | Lends of string
  | Lends_room of int
  | Mailbox_full
  | Resource_fault of Eval_types.fault

type choice =
  | Turn of { process : Value.address; supplied : supplied }
  | Observe of Logical_time.ticks
  | Fire of { process : Value.address; token : Mailbox.token }
  | Signal of { process : Value.address; device : int }

type misfit =
  | No_process
  | Waits
  | Not_a_send
  | Not_a_resource_fault
  | Not_due
  | Not_watched
  | Not_a_call
  | Already_lent
  | Not_an_opening
  | Not_a_reading

(* Whether a process ends with the fault for want of something the evaluator
   has without limit, or by the clock: never by what the program computes. *)
let is_resource_fault : Eval_types.fault -> bool = function
  | Region_limit | Heap_limit | Stack_limit | Loan_expired | Quota -> true
  | Overflow | Divide_by_zero | Bounds | Object_too_large | Unreachable | Bad_message -> false

(* ---- The state between two acts ---- *)

type live = {
  address : Value.address;
  messages : Types.t option;
  next : Eval.process;
  mailbox : Mailbox.t;
  lent : int list;  (** the devices of its open scopes, the innermost first *)
}

(* The clock as last observed, and the live processes by slot. *)
type state = { clock : Logical_time.ticks; processes : live Slots.t }

let first t =
  let processes =
    List.fold_left
      (fun processes (start : Eval.start) ->
        let next = Eval.process t.outcome ~step_bound:t.step_bound start in
        let { address; messages; _ } : Eval.start = start in
        let registrations = List.assoc address.slot t.registrations in
        Slots.add address.slot
          { address; messages; next; mailbox = Mailbox.empty ~registrations; lent = [] }
          processes)
      Slots.empty t.starts
  in
  { clock = 0; processes }

let live_at state (address : Value.address) =
  match Slots.find_opt address.slot state.processes with
  | Some live when live.address = address -> Some live
  | Some _ | None -> None

let live_of_service t state class_name =
  Option.bind (List.assoc_opt class_name t.services) (live_at state)

let receiver t state : destination -> live option = function
  | To_process address -> live_at state address
  | To_service { class_name } -> live_of_service t state class_name

(* The deadline of a receive, which never comes where it has none. *)
let deadline_of = Option.value ~default:Logical_time.time_end

let waits { clock; _ } { next; mailbox; _ } =
  match next with
  | Receives { deadline; _ } -> (
      match Mailbox.head mailbox with
      | Dead_marker _ | Item _ -> false
      | Empty -> clock < deadline_of deadline)
  | Sleeps_past { instant; _ } -> clock <= instant
  | Sends _ | Looks_up _ | Makes_instant _ | Calls_device _ | Opens_scope _ | Closes_scope _
  | Registers _ | Watches _ | Expects _ | Replies _ | Cancels _
  | Returned | Stopped _ ->
      false

let with_live state live =
  { state with processes = Slots.add live.address.slot live state.processes }

let bytes_of t { messages; _ } message =
  match messages with
  | Some messages -> Message_codec.encode t.codec messages message
  | None -> Internal_error.unlocated "App_run: a message to a process without a mailbox"

(* The registration of [message] that [register] makes, or none where it ends its
   process: its message is above the limit, or no slot is free. *)
let registered t live message register =
  let bytes = bytes_of t live message in
  if String.length bytes <= t.message_limit then register bytes else None

(* The token of a timer and the mailbox behind it, if any, and when it is due. *)
let timer t state live ~microseconds ~repeats message =
  let period = Logical_time.period ~hz:t.tick_hz microseconds in
  let due = Logical_time.after state.clock period in
  let period = if repeats then Some period else None in
  (registered t live message (Mailbox.register live.mailbox ~due ~period), due)

(* The token of a watch and the mailbox behind it, if any. *)
let watching t live ~device message = registered t live message (Mailbox.watch live.mailbox ~device)

(* What a send comes to, its reasons for a refusal looked for in the order of
   [Eval_types.refusal], with the bytes and the receiver of one that is
   delivered. *)
type delivery = To of { receiver : live; bytes : string } | Not_delivered of Eval_types.refusal

let delivery t state supplied destination message =
  match receiver t state destination with
  | None -> Not_delivered Closed
  | Some receiver ->
      let bytes = bytes_of t receiver message in
      if String.length bytes > t.message_limit then Not_delivered Too_large
      else if supplied = Mailbox_full then Not_delivered Full
      else To { receiver; bytes }

(* Gives up what a process still has to evaluate. *)
let abandon live =
  match live.next with
  | Sends { abandon; _ }
  | Receives { abandon; _ }
  | Looks_up { abandon; _ }
  | Makes_instant { abandon; _ }
  | Sleeps_past { abandon; _ }
  | Calls_device { abandon; _ }
  | Opens_scope { abandon; _ }
  | Closes_scope { abandon; _ }
  | Registers { abandon; _ }
  | Watches { abandon; _ }
  | Expects { abandon; _ }
  | Replies { abandon; _ }
  | Cancels { abandon; _ } ->
      abandon ()
  | Returned | Stopped _ -> ()

let abandon_all state = Slots.iter (fun _ live -> abandon live) state.processes

(* ---- One act ---- *)

type answer =
  | Happened of event * state
  | Misfits of misfit
  | Gives_no_act of Eval.stopped

let acted state live act = Happened (Acted { process = live.address; act }, with_live state live)

let ended state live act =
  Happened
    ( Acted { process = live.address; act },
      { state with processes = Slots.remove live.address.slot state.processes } )

let send t state supplied live destination message resume =
  match delivery t state supplied destination message with
  | Not_delivered refusal ->
      let next = resume (Error refusal) in
      acted state { live with next } (Sent { destination; sent = Refused refusal })
  | To { receiver; bytes } ->
      let receiver = { receiver with mailbox = Mailbox.send receiver.mailbox bytes } in
      let state = with_live state receiver in
      (* The sender may be the receiver, whose mailbox has just changed. *)
      let sender = Option.value ~default:live (live_at state live.address) in
      acted state { sender with next = resume (Ok ()) } (Sent { destination; sent = Delivered bytes })

(* A receive that meets a dead marker removes it and is still to be done, so
   the process can act again.  Whether that comes before or after an arrival
   decides where a later timer of that slot stands. *)
let receive state live deadline closes resume =
  let took mailbox item act = acted state { live with mailbox; next = resume (Some item) } act in
  let head = Mailbox.head live.mailbox in
  match head with
  | Dead_marker mailbox -> acted state { live with mailbox } Removed_marker
  | Empty | Item _ -> (
      let has_record = head <> Empty in
      let does =
        Logical_time.receive_by ~has_record ~clock:state.clock ~deadline:(deadline_of deadline)
      in
      match (does, head) with
      | Takes, Item ((Message bytes as item), mailbox) -> took mailbox item (Received bytes)
      | Takes, Item ((Firing { token; missed; bytes } as item), mailbox) ->
          took mailbox item (Received_from_timer { token; missed; bytes })
      | Takes, Item ((Answer { token; bytes } as item), mailbox) ->
          took mailbox item (Received_answer { token; bytes })
      | Takes, Item ((Signal { token; bytes } as item), mailbox) ->
          took mailbox item (Received_signal { token; bytes })
      | Waits, _ -> Misfits Waits
      | Times_out, _ ->
          let mailbox = Option.fold ~none:live.mailbox ~some:(Mailbox.close live.mailbox) closes in
          acted state { live with mailbox; next = resume None } Gave_up
      | Takes, (Empty | Dead_marker _) ->
          Internal_error.unlocated "App_run: a receive that takes no item")

let make_instant t state live microseconds resume =
  let instant = Logical_time.(after state.clock (ticks ~hz:t.tick_hz microseconds)) in
  acted state { live with next = resume instant } (Made_instant instant)

(* No arrival ends a sleep: it stays in the mailbox. *)
let sleep state live instant resume =
  if state.clock <= instant then Misfits Waits
  else acted state { live with next = resume () } Slept

let look_up t state live class_name resume =
  let found = Option.map (fun live -> live.address) (live_of_service t state class_name) in
  acted state { live with next = resume found } (Looked_up { class_name; found })

let call state live device (call : Device_kind.call) arguments resume supplied =
  let parts = List.length (Device_kind.answers call.called) in
  let answers = Option.value supplied ~default:(List.init parts (fun _ -> Exact.zero)) in
  if List.length answers <> parts then Misfits Not_a_call
  else
    acted state
      { live with next = resume answers }
      (Called { device; operation = call.number; arguments; answers })

(* What the driver answers where an operation of this form opens its scope. *)
let opening_of ({ called; _ } : Device_kind.call) supplied : (Eval_types.opening, misfit) result =
  match (supplied, called.form) with
  | Nothing, (Take | Take_prefix) -> Ok (Lent (Bytes ""))
  | Nothing, Fill -> Ok (Lent (Room 0))
  | Lends bytes, (Take | Take_prefix) -> Ok (Lent (Bytes bytes))
  | Lends_room capacity, Fill when capacity >= 0 -> Ok (Lent (Room capacity))
  | (Lends _ | Lends_room _), _ -> Error Not_an_opening
  | Answers (status :: _ as answers), (Take | Take_prefix | Fill)
    when List.compare_lengths answers (Device_kind.answers called) = 0
         && not (Exact.equal status Exact.zero) ->
      Ok (Declined answers)
  | Answers _, _ -> Error Not_a_call
  | Mailbox_full, _ -> Error Not_a_send
  | Resource_fault _, _ -> Error Not_a_resource_fault
  | Nothing, Call -> Internal_error.unlocated "App_run: a call that opens a scope"

let open_scope state live device (call : Device_kind.call) arguments resume supplied =
  let opened opening lent =
    acted state
      { live with lent; next = resume opening }
      (Opened { device; operation = call.number; arguments; opening })
  in
  match opening_of call supplied with
  | Error misfit -> Misfits misfit
  | Ok (Declined _ as opening) -> opened opening live.lent
  | Ok (Lent _) when List.mem device live.lent -> Misfits Already_lent
  | Ok (Lent _ as opening) -> opened opening (device :: live.lent)

let close_scope state live device (call : Device_kind.call) commit resume =
  let lent = List.tl live.lent in
  acted state
    { live with lent; next = resume () }
    (Closed { device; operation = call.number; commit })

(* An evaluation that stopped has no act, whatever is supplied; a fault is one,
   to which nothing is. *)
let stop state supplied live (stopped : Eval.stopped) =
  match (stopped.stop, supplied) with
  | Fault fault, Nothing -> ended state live (Faulted fault)
  | Fault _, Mailbox_full -> Misfits Not_a_send
  | Fault _, Answers _ -> Misfits Not_a_call
  | Fault _, (Lends _ | Lends_room _) -> Misfits Not_an_opening
  | Fault _, Resource_fault _ -> Misfits Not_a_resource_fault
  | (Unsupported _ | Too_deep | Region_ended _ | Region_stored _ | Step_bound _), _ ->
      Gives_no_act stopped

let cut_short state live fault =
  abandon live;
  ended state live (Faulted fault)

(* The act of a registration, or the end of its process where it is none. *)
let enroll state live resume registered act =
  match registered with
  | Some (token, mailbox) -> acted state { live with mailbox; next = resume token } (act token)
  | None -> cut_short state live Quota

let register t state live ~microseconds ~repeats message resume =
  let registered, due = timer t state live ~microseconds ~repeats message in
  enroll state live resume registered (fun token -> Registered { token; due })

let watch t state live ~device message resume =
  enroll state live resume (watching t live ~device message) (fun token -> Watched { device; token })

let expect t state live resume =
  match Mailbox.expect live.mailbox with
  | Some ({ slot; serial }, token, mailbox) ->
      let target : Value.reply_address =
        { target = (live.address.slot * t.stride) + slot; serial }
      in
      acted state { live with mailbox; next = resume (token, target) } (Expected { target; token })
  | None -> cut_short state live Quota

(* [TooLarge] is decided before [Closed], so the type of the message comes from
   the class of the owner, which may have ended. *)
let reply t state live (address : Value.reply_address) message resume =
  let refused refusal =
    acted state
      { live with next = resume (Error refusal) }
      (Replied { target = address; sent = Refused refusal })
  in
  let slot = address.target / t.stride in
  let messages =
    match List.find_opt (fun ({ address; _ } : Eval.start) -> address.slot = slot) t.starts with
    | Some { messages = Some messages; _ } -> messages
    | Some { messages = None; _ } | None ->
        Internal_error.unlocated "App_run: a reply address that no process made"
  in
  let bytes = Message_codec.encode t.codec messages message in
  if String.length bytes > t.message_limit then refused Too_large
  else
    let target : Mailbox.target =
      { slot = address.target mod t.stride; serial = address.serial }
    in
    let answered owner =
      Option.map
        (fun mailbox -> { owner with mailbox })
        (Mailbox.answer owner.mailbox target bytes)
    in
    match Option.bind (Slots.find_opt slot state.processes) answered with
    | None -> refused Closed
    | Some owner ->
        let state = with_live state owner in
        (* The process may answer itself, whose mailbox has just changed. *)
        let replier = Option.value ~default:live (live_at state live.address) in
        acted state
          { replier with next = resume (Ok ()) }
          (Replied { target = address; sent = Delivered bytes })

let cancel state live token resume =
  let mailbox = Mailbox.cancel live.mailbox token in
  acted state { live with mailbox; next = resume () } (Canceled token)

(* A process that ends here for a reason from outside.  That a registration
   finds no slot is no such reason: it follows from the program. *)
let end_from_outside t state live (fault : Eval_types.fault) =
  match live.next with
  | Registers { microseconds; repeats; message; _ }
    when fault = Quota && Option.is_some (fst (timer t state live ~microseconds ~repeats message)) ->
      Misfits Not_a_resource_fault
  | Watches { device; message; _ }
    when fault = Quota && Option.is_some (watching t live ~device message) ->
      Misfits Not_a_resource_fault
  | Expects _ when fault = Quota && Mailbox.has_free_slot live.mailbox ->
      Misfits Not_a_resource_fault
  | Replies _ when fault = Quota -> Misfits Not_a_resource_fault
  | Registers _ | Watches _ | Expects _ | Replies _ | Sends _ | Receives _ | Looks_up _ | Makes_instant _ | Sleeps_past _ | Calls_device _
  | Opens_scope _ | Closes_scope _ | Cancels _ | Returned | Stopped _ ->
      cut_short state live fault

let act t state process supplied =
  match live_at state process with
  | None -> Misfits No_process
  | Some live -> (
      match (supplied, live.next) with
      | Resource_fault fault, _ when is_resource_fault fault ->
          end_from_outside t state live fault
      | Resource_fault _, _ -> Misfits Not_a_resource_fault
      | _, Stopped stopped -> stop state supplied live stopped
      | (Nothing | Mailbox_full), Sends { destination; message; resume; abandon = _ } ->
          send t state supplied live destination message resume
      | ( Mailbox_full,
          ( Receives _ | Looks_up _ | Makes_instant _ | Sleeps_past _ | Calls_device _
          | Opens_scope _ | Closes_scope _ | Registers _ | Watches _ | Expects _ | Replies _
          | Cancels _ | Returned ) ) ->
          Misfits Not_a_send
      | Nothing, Makes_instant { microseconds; resume; abandon = _ } ->
          make_instant t state live microseconds resume
      | Nothing, Sleeps_past { instant; resume; abandon = _ } -> sleep state live instant resume
      | Nothing, Calls_device { device; call = called; arguments; resume; abandon = _ } ->
          call state live device called arguments resume None
      | Answers answers, Calls_device { device; call = called; arguments; resume; abandon = _ } ->
          call state live device called arguments resume (Some answers)
      | ( (Nothing | Answers _ | Lends _ | Lends_room _),
          Opens_scope { device; call; arguments; resume; abandon = _ } ) ->
          open_scope state live device call arguments resume supplied
      | Answers _, _ -> Misfits Not_a_call
      | (Lends _ | Lends_room _), _ -> Misfits Not_an_opening
      | Nothing, Closes_scope { device; call; commit; resume; abandon = _ } ->
          close_scope state live device call commit resume
      | Nothing, Registers { microseconds; repeats; message; resume; abandon = _ } ->
          register t state live ~microseconds ~repeats message resume
      | Nothing, Watches { device; message; resume; abandon = _ } ->
          watch t state live ~device message resume
      | Nothing, Expects { resume; abandon = _ } -> expect t state live resume
      | Nothing, Replies { target; message; resume; abandon = _ } ->
          reply t state live target message resume
      | Nothing, Cancels { token; resume; abandon = _ } -> cancel state live token resume
      | Nothing, Looks_up { class_name; resume; abandon = _ } ->
          look_up t state live class_name resume
      | Nothing, Receives { deadline; closes; resume; abandon = _ } ->
          receive state live deadline closes resume
      | Nothing, Returned -> ended state live (Returned : act))

(* A clock never goes back, and nothing runs once it is at its end. *)
let observe state clock =
  if clock < state.clock || clock >= Logical_time.time_end then Misfits Not_a_reading
  else Happened (Observed clock, { state with clock })

let fire state process token =
  match live_at state process with
  | None -> Misfits No_process
  | Some live -> (
      match Mailbox.serve live.mailbox ~clock:state.clock token with
      | None -> Misfits Not_due
      | Some (count, mailbox) ->
          Happened (Fired { process; token; count }, with_live state { live with mailbox }))

(* A signal of a device, which comes when its driver has it come. *)
let signal state process device =
  match live_at state process with
  | None -> Misfits No_process
  | Some live -> (
      match Mailbox.signal live.mailbox ~device with
      | None -> Misfits Not_watched
      | Some (token, mailbox) ->
          Happened (Signaled { process; device; token }, with_live state { live with mailbox }))

let step t state = function
  | Turn { process; supplied } -> act t state process supplied
  | Observe clock -> observe state clock
  | Fire { process; token } -> fire state process token
  | Signal { process; device } -> signal state process device

(* ---- A run under a schedule ---- *)

type timer = { owner : Value.address; token : Mailbox.token }

type ending =
  | Quiet of { waiting : Value.address list }
  | Sleeps of { waiting : Value.address list; wake : Logical_time.ticks }
  | Schedule_ended of { ready : Value.address list; due : timer list }
  | Misfit of { choice : int; misfit : misfit }
  | Evaluation_stopped of { process : Value.address; stopped : Eval.stopped }

type run = { events : event list; ending : ending }

(* What an app can do with no later reading of the clock, or else when it can
   do something again. *)
type rest =
  | Can_act of { ready : Value.address list; due : timer list }
  | Until of { waiting : Value.address list; wake : Logical_time.ticks }
  | For_ever of { waiting : Value.address list }

let earliest = function [] -> None | time :: times -> Some (List.fold_left min time times)

(* When a process that waits can go on by the clock alone. *)
let wakes live =
  let deadline =
    match live.next with
    | Receives { deadline = Some deadline; _ } when deadline < Logical_time.time_end ->
        Some deadline
    | Sleeps_past { instant; _ } when instant < Logical_time.time_end - 1 -> Some (instant + 1)
    | Receives _ | Sends _ | Looks_up _ | Makes_instant _ | Sleeps_past _ | Calls_device _
    | Opens_scope _ | Closes_scope _ | Registers _ | Watches _ | Expects _ | Replies _
    | Cancels _ | Returned | Stopped _ ->
        None
  in
  List.filter_map Fun.id [ deadline; Mailbox.first_due live.mailbox ]

let rest state =
  let lives = List.map snd (Slots.bindings state.processes) in
  let waiting, ready = List.partition (waits state) lives in
  let addresses = List.map (fun live -> live.address) in
  let due_of live =
    List.map
      (fun token -> { owner = live.address; token })
      (Mailbox.due live.mailbox ~clock:state.clock)
  in
  match (addresses ready, List.concat_map due_of lives) with
  | [], [] -> (
      let waiting = addresses waiting in
      match earliest (List.concat_map wakes lives) with
      | Some wake -> Until { waiting; wake }
      | None -> For_ever { waiting })
  | ready, due -> Can_act { ready; due }

(* Whom a choice is about, for a stop of its evaluation. *)
let chosen = function
  | Turn { process; _ } | Fire { process; _ } | Signal { process; _ } -> process
  | Observe _ -> Internal_error.unlocated "App_run: an observation that evaluates"

let run t choices =
  let rec from state events number choices =
    let ending ending =
      abandon_all state;
      { events = List.rev events; ending }
    in
    match choices with
    | [] -> (
        match rest state with
        | For_ever { waiting } -> ending (Quiet { waiting })
        | Until { waiting; wake } -> ending (Sleeps { waiting; wake })
        | Can_act { ready; due } -> ending (Schedule_ended { ready; due }))
    | choice :: rest -> (
        match step t state choice with
        | Happened (event, state) -> from state (event :: events) (number + 1) rest
        | Misfits misfit -> ending (Misfit { choice = number; misfit })
        | Gives_no_act stopped ->
            ending (Evaluation_stopped { process = chosen choice; stopped }))
  in
  from (first t) [] 0 choices

(* ---- A recorded run compared ---- *)

type recording = { events : event list; whole : bool }

type evaluated =
  | Has of event
  | Cannot_act of misfit
  | Stops of Eval.stopped
  | Timer_due of timer
  | Wakes_at of Logical_time.ticks

type verdict =
  | Agrees
  | Agrees_as_prefix
  | Differs of { event : int; recorded : event option; evaluated : evaluated }
  | Undecided of { event : int; process : Value.address; stopped : Eval.stopped }

(* What the outside answered at a recorded act. *)
let supplied_at : act -> supplied = function
  | Sent { sent = Refused Full; _ } -> Mailbox_full
  | Called { answers; _ } | Opened { opening = Declined answers; _ } -> Answers answers
  | Opened { opening = Lent (Bytes bytes); _ } -> Lends bytes
  | Opened { opening = Lent (Room capacity); _ } -> Lends_room capacity
  | Faulted fault when is_resource_fault fault -> Resource_fault fault
  | Sent { sent = Refused (Closed | Too_large) | Delivered _; _ }
  | Expected _ | Replied _ | Received_answer _ | Received_signal _ | Watched _
  | Received _ | Received_from_timer _ | Gave_up | Removed_marker | Made_instant _ | Slept | Registered _ | Canceled _
  | Looked_up _ | Closed _ | Returned | Faulted _ ->
      Nothing

(* The choice that a recorded event answers. *)
let choice_of = function
  | Acted { process; act } -> Turn { process; supplied = supplied_at act }
  | Observed clock -> Observe clock
  | Fired { process; token; _ } -> Fire { process; token }
  | Signaled { process; device; _ } -> Signal { process; device }

let registers live =
  match live.next with
  | Registers _ | Watches _ | Expects _ -> true
  | Sends _ | Receives _ | Replies _ | Looks_up _ | Makes_instant _ | Sleeps_past _ | Calls_device _
  | Opens_scope _ | Closes_scope _ | Cancels _ | Returned | Stopped _ ->
      false

(* Whether the recorded event ends a process for a reason that the evaluator
   cannot see.  It sees whether a registration is allowed. *)
let ends_early state = function
  | Observed _ | Fired _ | Signaled _ -> false
  | Acted { process; act } -> (
      match supplied_at act with
      | Nothing | Answers _ | Lends _ | Lends_room _ | Mailbox_full -> false
      | Resource_fault fault ->
          not (fault = Quota && Option.fold ~none:false ~some:registers (live_at state process)))

(* Whether a stop is the evaluator's own, which says nothing of the program; a
   value that outlives its region does. *)
let says_nothing (stopped : Eval.stopped) =
  match stopped.stop with
  | Unsupported _ | Too_deep | Step_bound _ -> true
  | Region_ended _ | Region_stored _ | Fault _ -> false

let judged_stop event recorded process stopped =
  if says_nothing stopped then Undecided { event; process; stopped }
  else Differs { event; recorded; evaluated = Stops stopped }

(* What the first of the processes [ready] to give an act does, where the record
   says that nothing happens again; [undecided] is the verdict where none gives
   one, that of the first which did not. *)
let rec not_quiet t state number undecided ready =
  match ready with
  | [] -> (undecided, state)
  | process :: rest -> (
      let differs evaluated =
        (Some (Differs { event = number; recorded = None; evaluated }), state)
      in
      match act t state process Nothing with
      | Happened (event, state) ->
          (Some (Differs { event = number; recorded = None; evaluated = Has event }), state)
      | Misfits misfit -> differs (Cannot_act misfit)
      | Gives_no_act stopped when says_nothing stopped ->
          let first = Undecided { event = number; process; stopped } in
          not_quiet t state number (Some (Option.value ~default:first undecided)) rest
      | Gives_no_act stopped -> differs (Stops stopped))

(* The verdict on a record that ends at [state], after [number] events that
   agree: an app that was quiet has nothing that can still happen.  [cut] says
   that a process ended for a reason the evaluator cannot see. *)
let at_end t state number ~cut ~whole =
  let agrees = if whole && not cut then Agrees else Agrees_as_prefix in
  let differs evaluated = Differs { event = number; recorded = None; evaluated } in
  if not whole then (agrees, state)
  else
    match rest state with
    | For_ever _ -> (agrees, state)
    | Until { wake; _ } -> (differs (Wakes_at wake), state)
    | Can_act { due = timer :: _; _ } -> (differs (Timer_due timer), state)
    | Can_act { ready; due = [] } ->
        let verdict, state = not_quiet t state number None ready in
        (Option.value ~default:agrees verdict, state)

(* The verdict on the recorded events from [number] on, and the last state. *)
let rec compared t state number ~cut ~whole events =
  match events with
  | [] -> at_end t state number ~cut ~whole
  | recorded :: rest -> (
      let differs evaluated =
        Differs { event = number; recorded = Some recorded; evaluated }
      in
      let cut = cut || ends_early state recorded in
      let without_supply = function
        | Turn { process; supplied = _ } -> Turn { process; supplied = Nothing }
        | (Observe _ | Fire _ | Signal _) as choice -> choice
      in
      let rec against choice =
        match step t state choice with
        | Happened (event, state) when event = recorded ->
            compared t state (number + 1) ~cut ~whole rest
        | Happened (event, state) -> (differs (Has event), state)
        (* The record has a send into a full mailbox where the evaluator has
           another act: the difference is that act. *)
        | Misfits Not_a_send -> against (without_supply choice)
        | Misfits
            ((No_process | Waits | Not_a_resource_fault | Not_due | Not_watched | Not_a_reading
            | Not_a_call | Already_lent | Not_an_opening) as misfit) ->
            (differs (Cannot_act misfit), state)
        | Gives_no_act stopped ->
            (judged_stop number (Some recorded) (chosen choice) stopped, state)
      in
      against (choice_of recorded))

let compare t { events; whole } =
  let verdict, state = compared t (first t) 0 ~cut:false ~whole events in
  abandon_all state;
  verdict

(* ---- Text ---- *)

let address_text address = Value_text.describe (Process (Address address))

let destination_text : destination -> string = function
  | To_process address -> address_text address
  | To_service { class_name } -> (
      (* A recorded name is any bytes. *)
      match Source_text.of_utf_8 class_name with
      | Some name ->
          Value_text.describe (Process (Class { class_name = Source_text.escaped name }))
      | None -> "a service whose name is no text")

let bytes_text bytes =
  if bytes = "" then "no bytes"
  else
    String.concat " "
      (List.map
         (fun byte -> Printf.sprintf "%02x" (Char.code byte))
         (List.of_seq (String.to_seq bytes)))

let target_text address = Value_text.describe (Process (Reply_target address))

let parts_text parts = String.concat " " (List.map Exact.to_string parts)

let opening_text : Eval_types.opening -> string = function
  | Lent (Bytes bytes) -> "is lent " ^ bytes_text bytes
  | Lent (Room capacity) -> Printf.sprintf "is lent room for %d bytes" capacity
  | Declined parts -> Printf.sprintf "is declined (%s)" (parts_text parts)

let commit_text : Eval_types.commit -> string = function
  | Took_whole -> "takes it whole"
  | Took_prefix count -> Printf.sprintf "takes %d bytes" count
  | Sent_bytes bytes -> "sends " ^ bytes_text bytes
  | Sent_nothing -> "sends nothing"

let act_text = function
  | Sent { destination; sent = Delivered bytes } ->
      Printf.sprintf "sends %s to %s" (bytes_text bytes) (destination_text destination)
  | Sent { destination; sent = Refused refusal } ->
      Printf.sprintf "is refused a send to %s: %s" (destination_text destination)
        (Eval.refusal_name refusal)
  | Received bytes -> "receives " ^ bytes_text bytes
  | Received_from_timer { token; missed; bytes } ->
      Printf.sprintf "receives %s from timer %d, %d missed" (bytes_text bytes) token missed
  | Expected { target; token } ->
      Printf.sprintf "opens %s with token %d" (target_text target) token
  | Replied { target; sent = Delivered bytes } ->
      Printf.sprintf "answers %s with %s" (target_text target) (bytes_text bytes)
  | Replied { target; sent = Refused refusal } ->
      Printf.sprintf "is refused an answer to %s: %s" (target_text target)
        (Eval.refusal_name refusal)
  | Received_answer { token; bytes } ->
      Printf.sprintf "receives %s as the answer of token %d" (bytes_text bytes) token
  | Received_signal { token; bytes } ->
      Printf.sprintf "receives %s from watch %d" (bytes_text bytes) token
  | Gave_up -> "receives nothing by its deadline"
  | Removed_marker -> "removes the place of a canceled registration"
  | Called { device; operation; arguments; answers } ->
      Printf.sprintf "calls operation %d of device %d with (%s), answered (%s)" operation device
        (parts_text arguments) (parts_text answers)
  | Opened { device; operation; arguments; opening } ->
      Printf.sprintf "opens operation %d of device %d with (%s) and %s" operation device
        (parts_text arguments) (opening_text opening)
  | Closed { device; operation; commit } ->
      Printf.sprintf "closes operation %d of device %d and %s" operation device
        (commit_text commit)
  | Made_instant instant -> Printf.sprintf "makes the instant %d" instant
  | Slept -> "ends a sleep"
  | Registered { token; due } -> Printf.sprintf "registers timer %d, due at %d" token due
  | Watched { device; token } -> Printf.sprintf "watches device %d by token %d" device token
  | Canceled token -> Printf.sprintf "cancels registration %d" token
  | Looked_up { class_name; found } ->
      Printf.sprintf "looks up %s: %s"
        (destination_text (To_service { class_name }))
        (match found with Some address -> address_text address | None -> "no process")
  | Returned -> "returns"
  | Faulted fault -> "ends with the fault " ^ Core_print.fault_name fault

let describe_event = function
  | Acted { process; act } -> address_text process ^ " " ^ act_text act
  | Observed clock -> Printf.sprintf "the clock is read: %d" clock
  | Fired { process; token; count } ->
      Printf.sprintf "timer %d of %s fires %d times" token (address_text process) count
  | Signaled { process; device; token } ->
      Printf.sprintf "device %d of %s signals its watch %d" device (address_text process) token

let misfit_text = function
  | No_process -> "the process has ended or never was"
  | Waits -> "the process waits"
  | Not_a_send -> "the process does not send"
  | Not_a_resource_fault -> "the process has no such fault from outside"
  | Not_due -> "the process has no such timer that is due"
  | Not_watched -> "the process has no watch of the device"
  | Not_a_call -> "the process calls no device that answers in so many parts"
  | Already_lent -> "the device has lent its memory already"
  | Not_an_opening -> "the process begins no operation that is lent so much"
  | Not_a_reading -> "the clock has not gone back, nor is it at its end"

let describe_verdict = function
  | Agrees -> "agrees"
  | Agrees_as_prefix -> "agrees as far as the record goes"
  | Undecided { event; process; stopped } ->
      Printf.sprintf "undecided at event %d of %s: %s" event (address_text process)
        (Eval.describe_stop stopped)
  | Differs { event; recorded; evaluated } ->
      let recorded =
        match recorded with
        | Some recorded -> describe_event recorded
        | None -> "nothing happens again"
      in
      let evaluated =
        match evaluated with
        | Has evaluated -> describe_event evaluated
        | Cannot_act misfit -> misfit_text misfit
        | Timer_due { owner; token } ->
            Printf.sprintf "timer %d of %s is due" token (address_text owner)
        | Wakes_at time -> Printf.sprintf "something happens at %d" time
        | Stops stopped -> Eval.describe_stop stopped
      in
      Printf.sprintf "differs at event %d: recorded: %s; evaluated: %s" event recorded evaluated
