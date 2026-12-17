(** Env: the environment, what each value name and each type name in scope
    means.  The two are separate name spaces, as in SML: a type and a value
    may have one name. *)

type entry =
  | Value of { var : Value_var.t; scheme : Types.scheme }
  | Constructor of { con : Constructor.t; scheme : Types.scheme }

(** One name a declaration or pattern binds.  A type name's [definition]
    quantifies its parameters, in order, over the type it stands for
    (Types.apply): a datatype applied to them, or an abbreviation's
    expansion. *)
type binding =
  | Value_name of { name : string; entry : entry }
  | Type_name of { name : string; definition : Types.scheme }

type t

val empty : t

(** [find env name] is what the value name [name] means in [env], if it is
    bound. *)
val find : t -> string -> entry option

(** [find_type env name] is the definition of the type name [name] in
    [env], if it is bound. *)
val find_type : t -> string -> Types.scheme option

(** [extend env bindings] is [env] with [bindings] added in order, each
    shadowing an earlier binding of its name in its name space. *)
val extend : t -> binding list -> t
