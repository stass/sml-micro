(* Constructor: datatype constructors, identified by datatype and position.
   Entry points: the initial constructors, [of_datatype], [sibling],
   [equal].  Callers: Initial, Infer, and the stages that read the typed
   tree. *)

type t = {
  tycon : Types.tycon;
  index : int;
  name : string;
  has_argument : bool;
}

let builtin tycon ~index ~name ~has_argument =
  { tycon = Types.Builtin tycon; index; name; has_argument }

let bool_false = builtin Bool ~index:0 ~name:"false" ~has_argument:false

let bool_true = builtin Bool ~index:1 ~name:"true" ~has_argument:false

let nil = builtin List ~index:0 ~name:"nil" ~has_argument:false

let cons = builtin List ~index:1 ~name:"::" ~has_argument:true

let of_declared datatype index (declared : Types.declared_constructor) =
  {
    tycon = Types.Datatype datatype;
    index;
    name = declared.constructor_name;
    has_argument = declared.has_argument;
  }

let of_datatype datatype =
  List.mapi (of_declared datatype) (Types.constructors datatype)

let sibling constructor index =
  match constructor.tycon with
  | Builtin Bool -> List.nth_opt [ bool_false; bool_true ] index
  | Builtin List -> List.nth_opt [ nil; cons ] index
  | Builtin (Integer _ | Float _ | Char | String | Ref) -> None
  | Datatype datatype ->
      Option.map
        (of_declared datatype index)
        (Types.constructor_at datatype index)

let equal a b = Types.same_tycon a.tycon b.tycon && Int.equal a.index b.index
