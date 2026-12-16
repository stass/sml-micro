(** What an smlmc argument list asks for, and smlmc's answer. *)

(** What reading a file gave. *)
type input =
  | Contents of string
  | Too_large  (** the file holds more bytes than the limit asked for *)
  | Unreadable of string
      (** the system's reason, a fixed text that names no path *)

(** A file to write: its path, as given, and its bytes. *)
type file = { path : string; contents : string }

(** The answer: the file to write, if any; text for standard output and
    standard error; the exit status.  Smlmc writes the file first; if that
    fails, it reports the failure in place of the rest. *)
type outcome = {
  status : int;
  stdout : string;
  stderr : string;
  write : file option;
}

(** [run ~read args] answers the arguments that follow the program name.
    [read ~path ~limit] is the contents of the file at [path] when it holds
    at most [limit] bytes. *)
val run : read:(path:string -> limit:int -> input) -> string list -> outcome
