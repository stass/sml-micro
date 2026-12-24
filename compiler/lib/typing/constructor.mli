(** Constructor: the value constructors of datatypes.  A constructor is
    its datatype and its position among the datatype's constructors, in
    declaration order; its type scheme lives in the environment that binds
    its name (Env).  Declared datatypes add their own; these are the
    constructors of the initial [bool], [list], [option] and [result]. *)

(** The datatype a constructor builds: a built-in one or a declared one,
    never an abstract type. *)
type owner = Builtin of Types.builtin | Declared of Types.datatype

type t = private {
  owner : owner;
  index : int;  (** from 0, in declaration order *)
  name : string;
  has_argument : bool;
}

val bool_false : t

val bool_true : t

val nil : t

(** [::], the constructor that the operator [::] always names. *)
val cons : t

(** [NONE] and [SOME] of ['a option]. *)
val none : t

val some : t

(** [Ok] and [Err] of [('ok, 'err) result]. *)
val ok : t

val err : t

(** [ref], which creates a ref cell holding its argument *)
val ref_cell : t

(** [of_builtin builtin] is every constructor of a datatype the compiler
    declares (Initial), in declaration order; none for another built-in
    type. *)
val of_builtin : Types.builtin -> t list

(** [of_datatype datatype] is every constructor of a declared [datatype],
    in declaration order (Types.constructors). *)
val of_datatype : Types.datatype -> t list

(** [of_parse_reason reason] is the constructor of [Types.parse_failure]
    that stands for [reason]. *)
val of_parse_reason : Types.parse_reason -> t

(** [of_origin_kind kind] is the constructor of [Types.origin] that stands for
    [kind]. *)
val of_origin_kind : Isa.origin_kind -> t

(** [sibling constructor index] is the constructor at [index] of the type
    [constructor] belongs to, if it has one, without listing the others. *)
val sibling : t -> int -> t option

(** [redeclarable constructor] says whether a [datatype] may declare a
    constructor of [constructor]'s name again: not one of [bool] or
    [list], whose meaning [if], list patterns and literals rely on, as in
    SML. *)
val redeclarable : t -> bool

val equal : t -> t -> bool
