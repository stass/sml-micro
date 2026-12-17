(** Spawn: the compiler's one way to run another program (CLAUDE.md,
    "Subprocesses"): from an argument vector, never through a shell, with
    its output captured up to a bound and its run bounded in time. *)

(** How the program ended. *)
type ending =
  | Exited of int  (** it exited with this status *)
  | Signaled of int  (** a signal ended it: OCaml's number for it *)
  | Timed_out  (** it ran past the time allowed and was killed *)

(** What the program wrote to its standard output and standard error,
    one stream in the order written: at most the bound asked for, and
    [truncated] when it wrote more. *)
type finished = { ending : ending; output : string; truncated : bool }

(** [run ~program ~arguments ~environment ~output_limit ~seconds] runs
    the executable file at [program], an absolute or relative path that is
    never looked up in [PATH], with argument vector [program :: arguments]
    and exactly the variables [environment] (each [NAME=VALUE]), standard
    input from the null device, and standard output and standard error
    into one pipe read to its end.  Bytes past [output_limit] are read
    and dropped, so the program never blocks on a full pipe.  A program
    still running [seconds] after it started is killed ([SIGKILL]) and
    reported [Timed_out].  [Error reason] when it cannot be started: the
    system's reason, which names no path.  An executable file the system
    cannot exec (no [#!] line) is run by [/bin/sh] as a script, as
    posix_spawn does; the arguments are never parsed by a shell. *)
val run :
  program:string ->
  arguments:string list ->
  environment:string list ->
  output_limit:int ->
  seconds:float ->
  (finished, string) result
