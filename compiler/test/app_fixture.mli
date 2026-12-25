(** App_fixture: the app of a source text as the evaluator runs it. *)

(** The kinds of device of a release, and one that the tests declare, a
    [Probe.device], whose calls have every sort of answer. *)
val kinds : Device_kind.structure list

(** [app ?kinds ~step_bound manifest text] is the app of the program [text] with the
    process classes of [manifest], under its message limit, over the kinds
    [kinds] of device, those above where none are given; [Failure] where
    the program has an error.  That its messages can be sent is not checked
    here: a build checks it (Driver.app). *)
val app : ?kinds:Device_kind.structure list -> step_bound:int -> Manifest.t -> string -> App_run.t

(** The project file [text], or [Failure] with why it is refused. *)
val manifest : string -> Manifest.t

(** The class of a file of one [[process]] table with the lines [lines]. *)
val process_class : string -> Manifest.process_class

(** The devices table and the [app] table of an empty project file. *)
val no_devices : Device_table.t

val no_table : Toml_table.t

(** How a run ended, in a few words that name the slots of its processes. *)
val ending_text : App_run.ending -> string

(** The events of a run in words, and behind them how it ended. *)
val text_of : App_run.run -> string list
