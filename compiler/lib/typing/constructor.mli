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

(** [of_datatype datatype] is every constructor of a declared [datatype],
    in declaration order (Types.constructors). *)
val of_datatype : Types.datatype -> t list

(** [sibling constructor index] is the constructor at [index] of the type
    [constructor] belongs to, if it has one, without listing the others. *)
val sibling : t -> int -> t option

val equal : t -> t -> bool
