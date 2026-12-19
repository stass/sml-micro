(** Program_shapes: the programs of a test directory, each compiled with
    the Basis to the core program of design 5 (entry [main]), with the
    layout of its datatype instances and its shapes (Layout.shapes). *)

(** [fail path message] prints [path: message] and exits with status 1. *)
val fail : string -> string -> 'a

(** [programs directory] is the path of every PROGRAM.sml of [directory],
    in name order. *)
val programs : string -> string list

(** [of_file path] is the layout and the shapes of the program at [path],
    and the program validated; a program that does not compile stops the
    run with its diagnostic. *)
val of_file : string -> Layout.t * Layout.shapes * Core_check.t
