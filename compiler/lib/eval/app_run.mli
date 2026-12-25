(** App_run: the processes of an app evaluated together, one act at a time in
    the order a schedule gives: the oracle of a compiled program with several
    processes.

    An act is what another process or a driver can tell: a send, a receive, an
    operation of a device, an end.  What
    a process evaluates between two acts no other can see, since processes
    share nothing, so the order of the acts decides everything, and a run is a
    function of the app and its schedule: the same schedule gives the same run.
    Nothing here reads a clock or draws a random number.

    Time is logical.  The clock is what the schedule last had it read, 0 at
    first, and a timer that is due fires when the schedule serves it, so every
    order of a send, a firing and a deadline is a schedule.  A process that waits
    with a deadline can act again once the clock is there.

    Every process that the app starts with exists from the first act on, so
    its start is no act.  An ended process stays ended.

    What a run cannot know it does not guess.  The evaluator has no limits, so
    that a mailbox was full, or that a process ended for want of memory, is an
    answer the schedule supplies.  [Closed] follows from the acts before the
    send, and [Too_large] from the bytes of the message and the app's limit.  A
    language fault follows from the program, and so does [Quota] where a timer
    finds no slot free. *)

(** A process class of the app, in the order of its manifest: [start]
    processes start with the app, and the class has [slots] slots.  Slots are
    numbered from 0, through the classes with [start] above 0 in order and then
    through the others in order, and [start] is at most [slots].  A class with one process
    from the start has a service; services are numbered likewise.  Each process
    can have [registrations] timers at a time. *)
type process_class = {
  name : string;
  entry : Process_entry.t;
  start : int;
  slots : int;
  registrations : int;
}

type t

(** [app typed classes ~number ~message_limit ~tick_hz ~step_bound] is the app of the program
    [typed], which its messages name by [number], from 0 to 65,535, as the
    engine's name its app, or why the evaluation of its top level stopped.  [typed] has
    passed the checks of a build, that of its messages included; a message is
    at most [message_limit] bytes; the top level, and each process until its
    end, takes at most [step_bound] steps; the clock counts [tick_hz] ticks a
    second, from 1,000 to 1,000,000,000.  [Invalid_argument] where an entry
    is not a function that a process can start at, or a class starts more
    processes than it has slots. *)
val app :
  Typed_tree.program ->
  process_class list ->
  number:int ->
  message_limit:int ->
  tick_hz:int ->
  step_bound:int ->
  (t, Eval.stopped) result

(** ---- Acts ---- *)

type destination = Eval_types.destination

type sent =
  | Delivered of string  (** the bytes of the message *)
  | Refused of Eval_types.refusal  (** nothing of the message was sent *)

type act =
  | Sent of { destination : destination; sent : sent }
  | Received of string  (** the bytes of a process's message *)
  | Received_from_timer of { token : Mailbox.token; missed : int; bytes : string }
      (** the message of a timer, which stands for [missed] firings beyond the
          first *)
  | Expected of { target : Value.reply_address; token : Mailbox.token }
      (** a reply target was opened *)
  | Replied of { target : Value.reply_address; sent : sent }
  | Received_answer of { token : Mailbox.token; bytes : string }
      (** the message that answered a reply target *)
  | Received_signal of { token : Mailbox.token; bytes : string }
      (** the message of a device's watch *)
  | Gave_up
      (** a receive whose deadline had come, with nothing to take, and which
          closed the reply target it named *)
  | Removed_marker
      (** a receive found the place of a canceled registration at the head of the mailbox
          and removed it; the receive itself is still to come *)
  | Made_instant of Logical_time.ticks
  | Slept  (** went on, the clock being later than the instant of its sleep *)
  | Called of { device : int; operation : int; arguments : Exact.t list; answers : Exact.t list }
      (** an operation, by its number, of the device in this place among those of
          the process, with what crossed and what the driver answered *)
  | Opened of {
      device : int;
      operation : int;
      arguments : Exact.t list;
      opening : Eval_types.opening;
    }
      (** an operation that lends memory was begun: what crossed, and what the
          driver lent or how it declined *)
  | Closed of { device : int; operation : int; commit : Eval_types.commit }
      (** the callback of the operation begun last and not yet closed has
          returned, and the driver has what it gives.  A process that ends with
          an operation open closes none: it took and sent nothing *)
  | Registered of { token : Mailbox.token; due : Logical_time.ticks }
  | Watched of { device : int; token : Mailbox.token }
      (** the watch of the device in this place among those of the process was set,
          and fired *)
  | Canceled of Mailbox.token
  | Looked_up of { class_name : string; found : Value.address option }
      (** the process that a service had, if one was live *)
  | Returned
  | Faulted of Eval_types.fault

type event =
  | Acted of { process : Value.address; act : act }
  | Observed of Logical_time.ticks  (** the clock was read, with this value *)
  | Fired of { process : Value.address; token : Mailbox.token; count : int }
      (** a timer of the process was served, for [count] of its due times *)
  | Signaled of { process : Value.address; device : int; token : Mailbox.token }
      (** a device of the process signaled, which fired its watch *)

(** [describe_event event] is one line of printable ASCII, whatever a
    recorded event holds. *)
val describe_event : event -> string

(** ---- A run under a schedule ---- *)

(** What the outside answers at an act. *)
type supplied =
  | Nothing
  | Answers of Exact.t list
      (** the act is a call on a device, whose driver answers these parts, or
          zeros where [Nothing] is supplied; or it opens a scope and the driver
          declines with these parts, the first the number of an error case *)
  | Lends of string
      (** the act opens the scope of a take, whose driver lends these bytes: of
          a stream what has arrived, of a long operation its outcome.  Where
          [Nothing] is supplied it lends none *)
  | Lends_room of int
      (** the act opens the scope of a fill, whose driver lends room for so many
          bytes, or for none where [Nothing] is supplied.  A device whose scope
          is open lends nothing more, in either form: its driver can only
          decline ([Already_lent]) *)
  | Mailbox_full
      (** the act is a send, and its destination has no room.  A send that is
          refused for a reason looked for before this one is refused for that
          one. *)
  | Resource_fault of Eval_types.fault
      (** the process ends here, before its next act, with a fault that is not
          the program's.  [Quota] is the program's at a registration, a reply
          target's among them *)

(** What happens next. *)
type choice =
  | Turn of { process : Value.address; supplied : supplied }  (** the process acts *)
  | Observe of Logical_time.ticks  (** the clock is read *)
  | Fire of { process : Value.address; token : Mailbox.token }
      (** a timer that is due is served.  An engine serves the due timers in one
          order; a schedule may take any. *)
  | Signal of { process : Value.address; device : int }
      (** the driver of the device signals, which it may at any time.  A signal of
          a device without a watch is owed to nobody and is no choice. *)

(** Why a choice cannot be. *)
type misfit =
  | No_process  (** none has this address, or it has ended *)
  | Waits
      (** it receives, its mailbox is empty, and its deadline has not come; or it
          sleeps, and the clock has not gone past the instant *)
  | Not_a_send  (** [Mailbox_full] for another act *)
  | Not_a_resource_fault  (** a fault that only the program can cause *)
  | Not_due  (** the process has no timer of this token that is due *)
  | Not_watched  (** the process has no watch of the device *)
  | Not_a_call
      (** [Answers] for another act, of another count of parts, or of a success
          where a scope opens, which is an answer that lends *)
  | Already_lent
      (** the act opens a scope of a device that has one open: its driver has
          lent the memory there is, and can only decline *)
  | Not_an_opening
      (** [Lends] for another act than the opening of a take, [Lends_room] for
          another than that of a fill, or room for less than nothing *)
  | Not_a_reading
      (** the clock would go back, or be at its end, where nothing runs *)

type timer = { owner : Value.address; token : Mailbox.token }

type ending =
  | Quiet of { waiting : Value.address list }
      (** every process waits for a message or has ended, so none acts again:
          no fault, and the end of any app whose processes serve others *)
  | Sleeps of { waiting : Value.address list; wake : Logical_time.ticks }
      (** every process waits or has ended, no timer is due, and at [wake], later
          than the clock, a deadline comes or a timer is due *)
  | Schedule_ended of { ready : Value.address list; due : timer list }
      (** these processes neither wait nor have ended, and these timers are due,
          one or more of the two together; a choice of a process gives its next
          act, or [Evaluation_stopped] *)
  | Misfit of { choice : int; misfit : misfit }
      (** the schedule is refused at its choice of this number, from 0 *)
  | Evaluation_stopped of { process : Value.address; stopped : Eval.stopped }
      (** the evaluator gives no act of the process, chosen next: its bound or
          its depth is reached, say *)

(** The events in their order, up to the ending. *)
type run = { events : event list; ending : ending }

val run : t -> choice list -> run

(** ---- A recorded run compared ---- *)

(** The events that a compiled program's run recorded, in their order.  [whole]
    says that the app was quiet at the end; a record that was cut, or a run
    whose fuel ended, is not whole. *)
type recording = { events : event list; whole : bool }

(** What the evaluator has where the record has something else. *)
type evaluated =
  | Has of event
  | Cannot_act of misfit
  | Stops of Eval.stopped
      (** a value that outlives its region, which a build refuses *)
  | Timer_due of timer
  | Wakes_at of Logical_time.ticks

type verdict =
  | Agrees  (** every act of every process, to the end *)
  | Agrees_as_prefix
      (** every recorded event, where the record is not whole or a process ended
          with a resource fault that the evaluator cannot see: nothing is said of what would have come after *)
  | Differs of { event : int; recorded : event option; evaluated : evaluated }
      (** at the act of this number, from 0; no recorded one where the record
          says that the app was quiet *)
  | Undecided of { event : int; process : Value.address; stopped : Eval.stopped }
      (** the evaluator stopped before this act of the process, at a bound of
          its own or at what it does not evaluate: neither agreement nor a
          difference *)

(** [compare t recording] evaluates the recorded events in their order, supplying
    what the outside answered, [Full] and the resource faults alone, and
    compares each event whole.  Whether the outside answered rightly is not
    judged here. *)
val compare : t -> recording -> verdict

val describe_verdict : verdict -> string
