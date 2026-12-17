(* Env: the environment, two maps from a name to its meaning, one for
   values and one for types, as SML keeps the two name spaces apart.
   Entry points: [find], [find_type], [extend].  Callers: Initial,
   Infer. *)

module Names = Map.Make (String)

type entry =
  | Value of { var : Value_var.t; scheme : Types.scheme }
  | Constructor of { con : Constructor.t; scheme : Types.scheme }

type binding =
  | Value_name of { name : string; entry : entry }
  | Type_name of { name : string; definition : Types.scheme }

type t = { values : entry Names.t; types : Types.scheme Names.t }

let empty = { values = Names.empty; types = Names.empty }

let find env name = Names.find_opt name env.values

let find_type env name = Names.find_opt name env.types

let add env = function
  | Value_name { name; entry } ->
      { env with values = Names.add name entry env.values }
  | Type_name { name; definition } ->
      { env with types = Names.add name definition env.types }

let extend env bindings = List.fold_left add env bindings
