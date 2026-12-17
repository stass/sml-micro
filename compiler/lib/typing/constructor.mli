(** Constructor: the value constructors of datatypes.  A constructor is
    its datatype and its position among the datatype's constructors, in
    declaration order; its type scheme lives in the environment that binds
    its name (Env).  Declared datatypes add their own; these are the
    constructors of the initial [bool] and [list]. *)

type t = private {
  tycon : Types.tycon;
  index : int;  (** from 0, in declaration order *)
  name : string;
  has_argument : bool;
}

val bool_false : t

val bool_true : t

val nil : t

(** [::], the constructor that the operator [::] always names. *)
val cons : t

(** [declared datatype ~index ~name ~has_argument] is the constructor at
    [index] of a declared [datatype]. *)
val declared :
  Types.datatype -> index:int -> name:string -> has_argument:bool -> t

val equal : t -> t -> bool
