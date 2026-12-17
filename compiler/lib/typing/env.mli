(** Env: the value environment, what each value name in scope means. *)

type entry =
  | Value of { var : Value_var.t; scheme : Types.scheme }
  | Constructor of { con : Constructor.t; scheme : Types.scheme }

(** One name a declaration or pattern binds. *)
type binding = { name : string; entry : entry }

type t

val empty : t

(** [find env name] is what [name] means in [env], if it is bound. *)
val find : t -> string -> entry option

(** [extend env bindings] is [env] with [bindings] added in order, each
    shadowing an earlier binding of its name. *)
val extend : t -> binding list -> t
