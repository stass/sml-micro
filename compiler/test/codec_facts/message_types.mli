(** Message_types: the types a test program names for the sendable check.
    Each top-level function of the program that its [main] reaches, [main]
    apart, takes one argument, a message of the type under test. *)

type t

(** [of_text text] is the program [text], elaborated with the Basis and
    settled from [main], or the diagnostic that refuses it. *)
val of_text : ?path:string -> string -> (t, string) result

(** The program, settled. *)
val settled : t -> Mono.t

(** The functions' names, in the order the settling met them. *)
val names : t -> string list

(** [ty t name] is the type of the message that the function [name] takes;
    [None] if there is no such function. *)
val ty : t -> string -> Types.t option

(** The layout of the program's datatypes. *)
val layout : t -> Layout.t

(** [check t ty ~limit] is Sendable.check of [ty], whose datatypes the
    program's functions name. *)
val check :
  t ->
  Types.t ->
  limit:int ->
  (Sendable.t, Sendable.error) result
