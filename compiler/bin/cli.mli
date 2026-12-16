(** What an smlmc argument list asks for, and smlmc's answer. *)

(** The answer: text for standard error, and the exit status. *)
type outcome = { status : int; stderr : string }

(** [run args] answers the arguments that follow the program name. *)
val run : string list -> outcome
