(* Env: the value environment, a map from a name to its meaning.  Entry
   points: [find], [extend].  Callers: Initial, Infer. *)

module Names = Map.Make (String)

type entry =
  | Value of { var : Value_var.t; scheme : Types.scheme }
  | Constructor of { con : Constructor.t; scheme : Types.scheme }

type binding = { name : string; entry : entry }

type t = entry Names.t

let empty = Names.empty

let find env name = Names.find_opt name env

let extend env bindings =
  List.fold_left
    (fun env { name; entry } -> Names.add name entry env)
    env
    bindings
