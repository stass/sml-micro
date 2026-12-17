(** Types: the types of SMLMicro values, and the operations inference
    performs on them (unification, generalization, instantiation).

    A type is a variable, a named type constructor applied to arguments, a
    function type, a tuple type or a record type.  Inference refines
    variables in place, so a type is only ever read through [view], which
    sees through every variable already solved.  Once Infer has finished a
    declaration at the top level, no operation here changes any type of
    it: every variable left in it is generic or open (Typed_tree).

    A type abbreviation is no type of its own: elaboration replaces it by
    its definition ([apply]), so every type here is already expanded. *)

(** The type constructors the compiler knows before any declaration: the
    initial environment's (Initial). *)
type builtin = Int | Bool | Char | String | List | Ref

(** A datatype a program declares.  Each declaration makes a new one,
    different from every other, whatever its name. *)
type datatype

(** A named type constructor. *)
type tycon = Builtin of builtin | Datatype of datatype

type t

(** A type variable.  Two variables are the same exactly when
    [same_variable] says so. *)
type variable

(** A record label: an alphanumeric identifier, or a positive decimal
    number without leading zeros (Ast.label). *)
type label = string

(** One field of a record type. *)
type field = { label : label; field_ty : t }

type view =
  | Variable of variable
  | Constructed of { tycon : tycon; args : t list }
      (** [int], ['a list]: as many arguments as the constructor takes *)
  | Function of { domain : t; range : t }
  | Tuple of t list  (** none ([unit]), or two or more components *)
  | Record of field list
      (** one or more fields with distinct labels, in label order (numbers
          first, in numeric order, then identifiers); never the labels [1]
          to [n] for an [n] other than one, which make the tuple type of
          [n] components, as in SML *)

val view : t -> view

val same_variable : variable -> variable -> bool

val same_tycon : tycon -> tycon -> bool

(** [compare_datatype a b] orders datatypes by declaration, for maps keyed
    by a datatype. *)
val compare_datatype : datatype -> datatype -> int

(** [arity tycon] is the number of arguments [tycon] takes. *)
val arity : tycon -> int

(** [constructed tycon args] is [tycon] applied to [args], which must be
    [arity tycon] types. *)
val constructed : tycon -> t list -> t

val arrow : domain:t -> range:t -> t

(** [tuple components] is the tuple type of [components], which are none
    (the type [unit]) or two or more. *)
val tuple : t list -> t

(** [record fields] is the record type of [fields], whose labels must be
    distinct: the tuple type when they are [1] to [n] for an [n] other
    than one, as in SML. *)
val record : (label * t) list -> t

(** [tuple_position label] is the component of a tuple that [label]
    names, from 1, if it is a number. *)
val tuple_position : label -> int option

(** [nullary_enum datatype] says whether [datatype] has two or more
    constructors and none takes an argument: the datatypes design 6
    represents as a scalar, and the only ones design 4's [=] applies to. *)
val nullary_enum : datatype -> bool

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
    new variables over [build] applied to them: the scheme of a
    constructor or a Basis function, or the definition of a type name,
    whose parameters are the quantified variables. *)
val generic_scheme : arity:int -> (t list -> t) -> scheme

(** [quantified_types scheme] is each variable [scheme] quantifies, as a
    type, in order. *)
val quantified_types : scheme -> t list

(** [same_quantified scheme body] is the scheme that quantifies the
    variables of [scheme] over [body], which holds no other generic
    variable: the constructors of a datatype share its type name's
    parameters, made once. *)
val same_quantified : scheme -> t -> scheme

(** [declare_datatype cx ~name ~arity ~constructor_arguments] is a new
    datatype named [name] (for diagnostics), different from every other,
    of [arity] parameters whose constructors, in order, take an argument
    where [constructor_arguments] says so. *)
val declare_datatype :
  cx -> name:string -> arity:int -> constructor_arguments:bool list -> datatype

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

(** [apply cx definition args] is the type a type name defined as
    [definition] stands for when applied to [args], one for each variable
    [definition] quantifies: its body with each of them replaced by its
    argument. *)
val apply : cx -> scheme -> t list -> t bounded

(** What a field selector finds in a type. *)
type selection =
  | Field of t
  | No_field  (** a type known not to have the field *)
  | Not_known  (** a variable: the type is not known yet *)

(** [select cx record_ty label] is the field [label] of [record_ty], a
    record type, or a tuple type for a numeric [label].  Each field
    passed is a step of the budget. *)
val select : cx -> t -> label -> selection bounded

(** [undetermined cx t] says whether [t] holds a variable that no
    generalization quantified: a type its declaration does not fix. *)
val undetermined : cx -> t -> bool bounded

(** [printed_name name] is a name a program declared (a datatype, a
    constructor, a record label), an identifier the lexer admitted, as a
    diagnostic prints it: cut short with [...] when long. *)
val printed_name : string -> string

(** [describe types] writes each type in SML syntax, naming variables
    ['a], ['b], ... in order of first appearance across all of [types], so
    the names agree between them.  A type too large to read is cut short
    with [...]. *)
val describe : t list -> string list
