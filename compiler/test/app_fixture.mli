(** App_fixture: the app of a source text as the evaluator runs it. *)

(** The kinds of device of a release, and one that the tests declare, a
    [Probe.device], whose calls have every sort of answer. *)
val kinds : Device_kind.structure list

(** [app ~step_bound manifest text] is the app of the program [text] with the
    process classes of [manifest], under its message limit; [Failure] where
    the program has an error.  That its messages can be sent is not checked
    here: a build checks it (Driver.app). *)
val app : step_bound:int -> Manifest.t -> string -> App_run.t

(** The devices table of a project file that has none. *)
val no_devices : Device_table.t
