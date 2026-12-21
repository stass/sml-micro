(* Env: the environment, three maps from a name to its meaning, one each
   for values, types and structures, as SML keeps the name spaces apart.
   A structure's meaning is the environment its body made: what its
   declarations bound, and nothing of the scope around it.  Opening one
   merges its maps into the scope's, so an [open] costs its structure's
   size once and keeps no copy of its names.  Entry points: [find],
   [find_type], [find_structure], [extend], [bindings], [size].  Callers:
   Initial, Infer. *)

module Names = Map.Make (String)

type entry =
  | Value of { var : Value_var.t; scheme : Types.scheme }
  | Constructor of { con : Constructor.t; scheme : Types.scheme }
  | Constructor_value of { con : Constructor.t; scheme : Types.scheme }
  | Primitive of Primitive.reference
  | Build of unit Build_form.destination

type t = {
  values : entry Names.t;
  types : Types.scheme Names.t;
  structures : t Names.t;
}

type binding =
  | Value_name of { name : string; entry : entry }
  | Type_name of { name : string; definition : Types.scheme }
  | Structure_name of { name : string; structure : t }
  | Opened of t

let empty =
  { values = Names.empty; types = Names.empty; structures = Names.empty }

let find env name = Names.find_opt name env.values

let find_type env name = Names.find_opt name env.types

let find_structure env path =
  List.fold_left
    (fun found name ->
      Option.bind found (fun structure ->
          Names.find_opt name structure.structures))
    (Some env)
    path

let add env = function
  | Value_name { name; entry } ->
      { env with values = Names.add name entry env.values }
  | Type_name { name; definition } ->
      { env with types = Names.add name definition env.types }
  | Structure_name { name; structure } ->
      { env with structures = Names.add name structure env.structures }
  | Opened structure ->
      let opened _ _ inner = Some inner in
      {
        values = Names.union opened env.values structure.values;
        types = Names.union opened env.types structure.types;
        structures = Names.union opened env.structures structure.structures;
      }

let extend env bindings = List.fold_left add env bindings

let bindings env =
  List.map (fun (name, entry) -> Value_name { name; entry })
    (Names.bindings env.values)
  @ List.map
      (fun (name, definition) -> Type_name { name; definition })
      (Names.bindings env.types)
  @ List.map
      (fun (name, structure) -> Structure_name { name; structure })
      (Names.bindings env.structures)

let size env =
  Names.cardinal env.values + Names.cardinal env.types
  + Names.cardinal env.structures
