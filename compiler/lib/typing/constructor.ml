(* Constructor: datatype constructors, identified by datatype and position.
   Entry points: the initial constructors, [declared], [equal].  Callers:
   Initial, Infer, and the stages that read the typed tree. *)

type t = {
  tycon : Types.tycon;
  index : int;
  name : string;
  has_argument : bool;
}

let constructor tycon ~index ~name ~has_argument =
  { tycon = Types.Builtin tycon; index; name; has_argument }

let bool_false = constructor Bool ~index:0 ~name:"false" ~has_argument:false

let bool_true = constructor Bool ~index:1 ~name:"true" ~has_argument:false

let nil = constructor List ~index:0 ~name:"nil" ~has_argument:false

let cons = constructor List ~index:1 ~name:"::" ~has_argument:true

let declared datatype ~index ~name ~has_argument =
  { tycon = Types.Datatype datatype; index; name; has_argument }

let equal a b = Types.same_tycon a.tycon b.tycon && Int.equal a.index b.index
