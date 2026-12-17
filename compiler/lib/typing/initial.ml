(* Initial: the minimal initial environment.  No operation changes a
   generic variable, so these schemes are constants every inference
   shares.  Entry points:
   [environment], [constructor_scheme], [basis_function_scheme].  Callers:
   Infer. *)

let int = Types.constructed (Builtin (Integer I32)) []

let bool = Types.constructed (Builtin Bool) []

let char = Types.constructed (Builtin Char) []

let string = Types.constructed (Builtin String) []

let unit = Types.tuple []

let list element = Types.constructed (Builtin List) [ element ]

let reference content = Types.constructed (Builtin Ref) [ content ]

let pair first second = Types.tuple [ first; second ]

let arrow domain range = Types.arrow ~domain ~range

let one_variable build = function
  | [ a ] -> build a
  | _ -> Internal_error.unlocated "initial scheme of the wrong arity"

let three_variables build = function
  | [ a; b; c ] -> build a b c
  | _ -> Internal_error.unlocated "initial scheme of the wrong arity"

let constructor_scheme (con : Constructor.t) =
  match con.tycon with
  | Builtin Bool -> Types.monomorphic bool
  | Builtin List ->
      if con.has_argument then
        Types.generic_scheme ~arity:1
          (one_variable (fun a -> arrow (pair a (list a)) (list a)))
      else Types.generic_scheme ~arity:1 (one_variable list)
  | Builtin (Integer _ | Float _ | Char | String | Ref) | Datatype _ ->
      Internal_error.unlocated "no initial constructor of this type"

(* A type name of the initial environment: its type constructor applied
   to its parameters. *)
let builtin_type name builtin =
  let tycon = Types.Builtin builtin in
  let definition =
    Types.generic_scheme ~arity:(Types.arity tycon) (Types.constructed tycon)
  in
  Env.Type_name { name; definition }

(* Design 4's integer and float types: [int] is [i32], [word] is [u32],
   [byte] is [u8], and [real] is [f64]. *)
let integer_names : (string * Types.integer) list =
  [ ("int", I32);
    ("i8", I8);
    ("i16", I16);
    ("i32", I32);
    ("i64", I64);
    ("u8", U8);
    ("u16", U16);
    ("u32", U32);
    ("u64", U64);
    ("word", U32);
    ("byte", U8) ]

let float_names : (string * Types.float_format) list =
  [ ("real", F64); ("f64", F64); ("f32", F32) ]

let environment =
  let constructor (con : Constructor.t) =
    Env.Value_name
      {
        name = con.name;
        entry = Constructor { con; scheme = constructor_scheme con };
      }
  in
  Env.extend
    Env.empty
    (List.map constructor
       [ Constructor.bool_false; Constructor.bool_true; Constructor.nil ]
    @ List.map
        (fun (name, integer) -> builtin_type name (Integer integer))
        integer_names
    @ List.map
        (fun (name, format) -> builtin_type name (Float format))
        float_names
    @ [ builtin_type "bool" Bool;
        builtin_type "char" Char;
        builtin_type "string" String;
        builtin_type "list" List;
        builtin_type "ref" Ref;
        Env.Type_name
          { name = "unit"; definition = Types.monomorphic unit } ])

(* The types the Basis declares for the functions operators name
   (design 4, "What each operator means"). *)
let basis_function_scheme ~structure ~name =
  match (structure, name) with
  | "List", "append" ->
      Some
        (Types.generic_scheme ~arity:1
           (one_variable (fun a -> arrow (pair (list a) (list a)) (list a))))
  | "String", "append" ->
      Some (Types.monomorphic (arrow (pair string string) string))
  | "General", "compose" ->
      Some
        (Types.generic_scheme ~arity:3
           (three_variables (fun a b c ->
                arrow (pair (arrow b c) (arrow a b)) (arrow a c))))
  | "General", "first" ->
      Some
        (Types.generic_scheme ~arity:1
           (one_variable (fun a -> arrow (pair a unit) a)))
  | "General", "assign" ->
      Some
        (Types.generic_scheme ~arity:1
           (one_variable (fun a -> arrow (pair (reference a) a) unit)))
  | _ -> None
