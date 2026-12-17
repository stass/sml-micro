(** Types: the types of SMLMicro values, and the operations inference
    performs on them (unification, generalization, instantiation).

    A type is a variable, a named type constructor applied to arguments, a
    function type or a tuple type.  Inference refines variables in place,
    so a type is only ever read through [view], which sees through every
    variable already solved.  Once Infer has finished a declaration at the
    top level, no operation here changes any type of it: every variable
    left in it is generic or open (Typed_tree). *)

(** The type constructors the compiler knows before any declaration: the
    initial environment's (Initial). *)
type builtin = Int | Bool | Char | String | List | Ref

(** A named type constructor.  Declared datatypes join as a second
    constructor of this type. *)
type tycon = Builtin of builtin

type t

(** A type variable.  Two variables are the same exactly when
    [same_variable] says so. *)
type variable

type view =
  | Variable of variable
  | Constructed of { tycon : tycon; args : t list }
      (** [int], ['a list]: as many arguments as the constructor takes *)
  | Function of { domain : t; range : t }
  | Tuple of t list  (** none ([unit]), or two or more components *)

val view : t -> view

val same_variable : variable -> variable -> bool

val same_tycon : tycon -> tycon -> bool

(** [arity tycon] is the number of arguments [tycon] takes. *)
val arity : tycon -> int

(** [constructed tycon args] is [tycon] applied to [args], which must be
    [arity tycon] types. *)
val constructed : tycon -> t list -> t

val arrow : domain:t -> range:t -> t

(** [tuple components] is the tuple type of [components], which are none
    (the type [unit]) or two or more. *)
val tuple : t list -> t

(** A type scheme: [body] with each of [quantified] standing for any
    type.  A monomorphic scheme quantifies nothing. *)
type scheme = private { quantified : variable list; body : t }

val monomorphic : t -> scheme

(** {1 Inference} *)

(** The state of one inference: the supply of fresh variables, the current
    let-nesting level and the work bound.  Variables made at a deeper
    level than the current one are exactly those a generalization at the
    current level may quantify. *)
type cx

val start : unit -> cx

(** [fresh cx] is a new variable at the current level. *)
val fresh : cx -> t

(** [generic_scheme ~arity build] is the scheme that quantifies [arity]
    new variables over [build] applied to them, for a type the initial
    environment declares. *)
val generic_scheme : arity:int -> (t list -> t) -> scheme

(** [with_inner_level cx f] runs [f] one let-nesting level deeper, for the
    definition of a binding that [close] then closes at the current
    level. *)
val with_inner_level : cx -> (unit -> 'a) -> 'a

(** The bounds on a walk of one type: its depth, which bounds the native
    stack, and the steps of all walks of one inference together, which
    bound its time where types grow exponentially. *)
type bound = Too_deep | Too_much_work

val max_depth : int

val max_steps : int

(** The answer of a walk that may meet a bound. *)
type 'a bounded = Within of 'a | Beyond of bound

type unification =
  | Unified
  | Mismatch  (** two different constructors, or arities that differ *)
  | Cyclic  (** a variable would have to contain itself (occurs check) *)

(** [unify cx ~expected ~found] makes the two types equal by solving
    variables in both.  After [Mismatch] or [Cyclic] the types are
    partly solved and inference stops. *)
val unify : cx -> expected:t -> found:t -> unification bounded

(** What [close] decided for one binding: the variables it quantified.
    Only [close] makes one, so a scheme quantifies only variables that
    generalization made generic. *)
type generalization

(** [close cx ~generalizable types] ends the inner level of a binding whose
    types are [types].  If [generalizable], every variable of the inner
    level in them becomes generic; otherwise (the value restriction) none
    does, and they join the current level, where a later generalization at
    this level cannot quantify them either. *)
val close : cx -> generalizable:bool -> t list -> generalization bounded

(** The variables [generalization] quantified, in order of first
    appearance. *)
val generalized : generalization -> variable list

(** [scheme generalization t] is the scheme of a binder of type [t] whose
    binding [generalization] closed. *)
val scheme : generalization -> t -> scheme

(** [instantiate cx scheme] is [scheme]'s body with a fresh variable for
    each quantified one. *)
val instantiate : cx -> scheme -> t bounded

(** [undetermined cx t] says whether [t] holds a variable that no
    generalization quantified: a type its declaration does not fix. *)
val undetermined : cx -> t -> bool bounded

(** [describe types] writes each type in SML syntax, naming variables
    ['a], ['b], ... in order of first appearance across all of [types], so
    the names agree between them.  A type too large to read is cut short
    with [...]. *)
val describe : t list -> string list
