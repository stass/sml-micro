(** App_fixture: the app of a source text as the evaluator runs it. *)

(** The kinds of device of a release, and one that the tests declare, a
    [Probe.device], whose calls have every sort of answer. *)
val kinds : Device_kind.structure list

(** [app ~step_bound manifest text] is the app of the program [text] with the
    process classes of [manifest], under its message limit; [Failure] where
    the program has an error.  That its messages can be sent is not checked
    here: a build checks it (Driver.app). *)
val app : step_bound:int -> Manifest.t -> string -> App_run.t

(** The project file [text], or [Failure] with why it is refused. *)
val manifest : string -> Manifest.t

(** The class of a file of one [[process]] table with the lines [lines]. *)
val process_class : string -> Manifest.process_class

(** The devices table and the [app] table of an empty project file. *)
val no_devices : Device_table.t

val no_table : Toml_table.t
