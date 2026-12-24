(** App_programs: apps of several processes that send each other messages,
    compiled and compared with the evaluator (app_differential.ml). *)

type t = {
  name : string;
  limit : int;  (** the app's message limit, in bytes *)
  classes : Manifest.process_class list;
  text : string;
  settled : int list;
      (** the slots of the processes whose acts no schedule changes *)
  shows : string list;
      (** what some run's acts must say (App_run.describe_event), so that the
          program reaches what it is written for *)
}

(** [echoes ~limit ~declarations ~ty ~values name]: two clients each send each
    of [values], of the type [ty], to a third process and send on what comes
    back, so each value is written from what was built and from what was
    received. *)
val echoes :
  ?shows:string list ->
  limit:int ->
  declarations:string ->
  ty:string ->
  values:string list ->
  string ->
  t

(** A player that answers each number with the next, and an asker that ends the
    game: the least that needs both halves of messaging. *)
val ping_pong : t

(** The programs written for one act or outcome each. *)
val written : t list

(** The programs that read the clock: a deadline against an answer in every order,
    an option of each layout taken by a deadline, and the arithmetic of time. *)
val timed : t list

(** The programs that register timers: ticks served late, cancellations before and
    after a firing, slots used again, a tick beside a message or a deadline, no
    registration free, and a message of each layout by a timer. *)
val timers : t list

(** The programs that ask where a message came from: which timer, how many ticks
    one stands for, a tick beside a process's message of the same value, and a
    message of each layout by each form. *)
val origins : t list

(** A question that two processes answer, and one that its process answers
    itself. *)
val answers_of_two : t

(** Programs that open reply targets and answer them. *)
val replies : t list

(** The messages of each kind of type. *)
val kinds : t list

(** [of_note note]: the whole programs that a note for programmers shows, [note]
    its Markdown text.  The [sml] blocks under one heading are one program, in
    order.  [Failure] where the headings with programs are not the ones known
    here, each with its process classes and the acts it shows. *)
val of_note : string -> t list
