(* App_run: the processes of an app under a schedule; app_run.mli states the
   contract.

   [act] is the one transition: a state and a choice give the event and the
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
}

type t = {
  outcome : Eval.outcome;
  codec : Message_codec.t;
  starts : Eval.start list;  (** the processes the app starts with, by slot *)
  services : (string * Value.address) list;  (** the process of each service *)
  message_limit : int;
  step_bound : int;
}

let messages_of { name; entry; _ } =
  match entry.form with
  | Process { message } -> Some message
  | Unit_function -> None
  | Other_type -> invalid_arg ("App_run.app: no process starts at the entry of class " ^ name)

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

let app program classes ~message_limit ~step_bound =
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
        { codec; entry = process_class.entry.var; address = first_of (first + i); messages })
  in
  let starts = List.concat_map starts_of placed in
  match outcome.stopped with
  | Some stopped -> Error stopped
  | None -> Ok { outcome; codec; starts; services; message_limit; step_bound }

(* ---- Acts ---- *)

type destination = Eval_types.destination
type sent = Delivered of string | Refused of Eval_types.refusal

type act =
  | Sent of { destination : destination; sent : sent }
  | Received of string
  | Looked_up of { class_name : string; found : Value.address option }
  | Returned
  | Faulted of Eval_types.fault

type event = { process : Value.address; act : act }

type supplied = Nothing | Mailbox_full | Resource_fault of Eval_types.fault
type choice = { process : Value.address; supplied : supplied }
type misfit = No_process | Waits | Not_a_send | Not_a_resource_fault

(* Whether a process ends with the fault for want of something the evaluator
   has without limit, or by the clock: never by what the program computes. *)
let is_resource_fault : Eval_types.fault -> bool = function
  | Region_limit | Heap_limit | Stack_limit | Loan_expired | Quota -> true
  | Overflow | Divide_by_zero | Bounds | Object_too_large | Unreachable | Bad_message -> false

(* ---- The state between two acts ---- *)

(* [mailbox] holds the bytes of the messages, first the one to take first.  In a
   comparison it is no longer than that of the recorded run, which is small, so
   appending copies little. *)
type live = {
  address : Value.address;
  messages : Types.t option;
  next : Eval.process;
  mailbox : string list;
}

(* The live processes by slot. *)
type state = live Slots.t

let first t : state =
  List.fold_left
    (fun state (start : Eval.start) ->
      let next = Eval.process t.outcome ~step_bound:t.step_bound start in
      let { address; messages; _ } : Eval.start = start in
      Slots.add address.slot { address; messages; next; mailbox = [] } state)
    Slots.empty t.starts

let live_at (state : state) (address : Value.address) =
  match Slots.find_opt address.slot state with
  | Some live when live.address = address -> Some live
  | Some _ | None -> None

let live_of_service t state class_name =
  Option.bind (List.assoc_opt class_name t.services) (live_at state)

let receiver t state : destination -> live option = function
  | To_process address -> live_at state address
  | To_service { class_name } -> live_of_service t state class_name

let waits { next; mailbox; _ } =
  match (next, mailbox) with
  | Receives _, [] -> true
  | Receives _, _ :: _ | (Sends _ | Looks_up _ | Returned | Stopped _), _ -> false

let with_live state live = Slots.add live.address.slot live state

(* What a send comes to, its reasons for a refusal looked for in the order of
   [Eval_types.refusal], with the bytes and the receiver of one that is
   delivered. *)
type delivery = To of { receiver : live; bytes : string } | Not_delivered of Eval_types.refusal

let delivery t state supplied destination message =
  match receiver t state destination with
  | None -> Not_delivered Closed
  | Some { messages = None; _ } ->
      Internal_error.unlocated "App_run: a send to a process without a mailbox"
  | Some ({ messages = Some messages; _ } as receiver) ->
      let bytes = Message_codec.encode t.codec messages message in
      if String.length bytes > t.message_limit then Not_delivered Too_large
      else if supplied = Mailbox_full then Not_delivered Full
      else To { receiver; bytes }

(* Gives up what a process still has to evaluate. *)
let abandon live =
  match live.next with
  | Sends { abandon; _ } | Receives { abandon; _ } | Looks_up { abandon; _ } -> abandon ()
  | Returned | Stopped _ -> ()

let abandon_all state = Slots.iter (fun _ live -> abandon live) state

(* ---- One act ---- *)

type answer =
  | Acted of act * state
  | Misfits of misfit
  | Gives_no_act of Eval.stopped

let ended state live act = Acted (act, Slots.remove live.address.slot state)

let send t state supplied live destination message resume =
  let sent outcome =
    match outcome with
    | Not_delivered refusal ->
        let next = resume (Error refusal) in
        (Refused refusal, with_live state { live with next })
    | To { receiver; bytes } ->
        let receiver = { receiver with mailbox = receiver.mailbox @ [ bytes ] } in
        let state = with_live state receiver in
        (* The sender may be the receiver, whose mailbox has just changed. *)
        let sender = Option.value ~default:live (live_at state live.address) in
        (Delivered bytes, with_live state { sender with next = resume (Ok ()) })
  in
  let sent, state = sent (delivery t state supplied destination message) in
  Acted (Sent { destination; sent }, state)

let receive state live resume =
  match live.mailbox with
  | [] -> Misfits Waits
  | bytes :: mailbox ->
      Acted (Received bytes, with_live state { live with next = resume bytes; mailbox })

let look_up t state live class_name resume =
  let found = Option.map (fun live -> live.address) (live_of_service t state class_name) in
  Acted (Looked_up { class_name; found }, with_live state { live with next = resume found })

let stop state supplied live (stopped : Eval.stopped) =
  match stopped.stop with
  | Fault _ when supplied = Mailbox_full -> Misfits Not_a_send
  | Fault fault -> ended state live (Faulted fault)
  | Unsupported _ | Too_deep | Region_ended _ | Region_stored _ | Step_bound _ ->
      Gives_no_act stopped

let cut_short state live fault =
  abandon live;
  ended state live (Faulted fault)

let act t state { process; supplied } =
  match live_at state process with
  | None -> Misfits No_process
  | Some live -> (
      match (supplied, live.next) with
      | Resource_fault fault, _ when is_resource_fault fault -> cut_short state live fault
      | Resource_fault _, _ -> Misfits Not_a_resource_fault
      | (Nothing | Mailbox_full), Sends { destination; message; resume; abandon = _ } ->
          send t state supplied live destination message resume
      | (Nothing | Mailbox_full), Stopped stopped -> stop state supplied live stopped
      | Mailbox_full, (Receives _ | Looks_up _ | Returned) -> Misfits Not_a_send
      | Nothing, Looks_up { class_name; resume; abandon = _ } ->
          look_up t state live class_name resume
      | Nothing, Receives { resume; abandon = _ } -> receive state live resume
      | Nothing, Returned -> ended state live (Returned : act))

(* ---- A run under a schedule ---- *)

type ending =
  | Quiet of { waiting : Value.address list }
  | Schedule_ended of { ready : Value.address list }
  | Misfit of { choice : int; misfit : misfit }
  | Evaluation_stopped of { process : Value.address; stopped : Eval.stopped }

type run = { events : event list; ending : ending }

(* The addresses of the processes that wait, and of those that can act. *)
let waiting_and_ready (state : state) =
  let waiting, ready = List.partition waits (List.map snd (Slots.bindings state)) in
  let addresses = List.map (fun live -> live.address) in
  (addresses waiting, addresses ready)

let run t choices =
  let rec from state events number choices =
    let ending ending =
      abandon_all state;
      { events = List.rev events; ending }
    in
    match choices with
    | [] -> (
        match waiting_and_ready state with
        | waiting, [] -> ending (Quiet { waiting })
        | _, ready -> ending (Schedule_ended { ready }))
    | (({ process; _ } : choice) as choice) :: rest -> (
        match act t state choice with
        | Acted (act, state) -> from state ({ process; act } :: events) (number + 1) rest
        | Misfits misfit -> ending (Misfit { choice = number; misfit })
        | Gives_no_act stopped -> ending (Evaluation_stopped { process; stopped }))
  in
  from (first t) [] 0 choices

(* ---- A recorded run compared ---- *)

type recording = { events : event list; whole : bool }
type evaluated = Acts of event | Cannot_act of misfit | Stops of Eval.stopped

type verdict =
  | Agrees
  | Agrees_as_prefix
  | Differs of { event : int; recorded : event option; evaluated : evaluated }
  | Undecided of { event : int; process : Value.address; stopped : Eval.stopped }

(* What the outside answered at a recorded act. *)
let supplied_at : act -> supplied = function
  | Sent { sent = Refused Full; _ } -> Mailbox_full
  | Faulted fault when is_resource_fault fault -> Resource_fault fault
  | Sent { sent = Refused (Closed | Too_large) | Delivered _; _ }
  | Received _ | Looked_up _ | Returned | Faulted _ ->
      Nothing

let ends_early act =
  match supplied_at act with
  | Resource_fault _ -> true
  | Nothing | Mailbox_full -> false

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
   says that none acts again; [undecided] is the verdict where none gives one,
   that of the first which did not. *)
let rec not_quiet t state number undecided ready =
  match ready with
  | [] -> (Option.value ~default:Agrees undecided, state)
  | process :: rest -> (
      let differs evaluated = Differs { event = number; recorded = None; evaluated } in
      match act t state { process; supplied = Nothing } with
      | Acted (act, state) -> (differs (Acts { process; act }), state)
      | Misfits misfit -> (differs (Cannot_act misfit), state)
      | Gives_no_act stopped when says_nothing stopped ->
          let first = Undecided { event = number; process; stopped } in
          not_quiet t state number (Some (Option.value ~default:first undecided)) rest
      | Gives_no_act stopped -> (differs (Stops stopped), state))

(* The verdict on a record that ends at [state], after [number] acts that agree:
   an app that was quiet has no process that can act. *)
let at_end t state number { events; whole } =
  match waiting_and_ready state with
  | _, (_ :: _ as ready) when whole -> not_quiet t state number None ready
  | _ ->
      let cut = List.exists (fun ({ act; _ } : event) -> ends_early act) events in
      ((if whole && not cut then Agrees else Agrees_as_prefix), state)

(* The verdict on the recorded acts from [number] on, and the last state. *)
let rec compared t state number recording (events : event list) =
  match events with
  | [] -> at_end t state number recording
  | ({ process; act = recorded_act } as event) :: rest -> (
      let differs evaluated = Differs { event = number; recorded = Some event; evaluated } in
      let rec against supplied =
        match act t state { process; supplied } with
        | Acted (act, state) when act = recorded_act ->
            compared t state (number + 1) recording rest
        | Acted (act, state) -> (differs (Acts { process; act }), state)
        (* The record has a send into a full mailbox where the evaluator has
           another act: the difference is that act. *)
        | Misfits Not_a_send -> against Nothing
        | Misfits ((No_process | Waits | Not_a_resource_fault) as misfit) ->
            (differs (Cannot_act misfit), state)
        | Gives_no_act stopped -> (judged_stop number (Some event) process stopped, state)
      in
      against (supplied_at recorded_act))

let compare t recording =
  let verdict, state = compared t (first t) 0 recording recording.events in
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

let act_text = function
  | Sent { destination; sent = Delivered bytes } ->
      Printf.sprintf "sends %s to %s" (bytes_text bytes) (destination_text destination)
  | Sent { destination; sent = Refused refusal } ->
      Printf.sprintf "is refused a send to %s: %s" (destination_text destination)
        (Eval.refusal_name refusal)
  | Received bytes -> "receives " ^ bytes_text bytes
  | Looked_up { class_name; found } ->
      Printf.sprintf "looks up %s: %s"
        (destination_text (To_service { class_name }))
        (match found with Some address -> address_text address | None -> "no process")
  | Returned -> "returns"
  | Faulted fault -> "ends with the fault " ^ Core_print.fault_name fault

let describe_event ({ process; act } : event) = address_text process ^ " " ^ act_text act

let misfit_text = function
  | No_process -> "has ended or never was"
  | Waits -> "waits for a message"
  | Not_a_send -> "does not send"
  | Not_a_resource_fault -> "has no such fault from outside"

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
        | None -> "every process waits or has ended"
      in
      let evaluated =
        match evaluated with
        | Acts evaluated -> describe_event evaluated
        | Cannot_act misfit -> "the process " ^ misfit_text misfit
        | Stops stopped -> Eval.describe_stop stopped
      in
      Printf.sprintf "differs at event %d: recorded: %s; evaluated: %s" event recorded evaluated
