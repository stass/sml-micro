(** Initial: what the compiler itself declares, the environment the Basis
    and then the program are elaborated in (Infer.program).

    The integer and float types of SMLMicro ([int], [i8] to [u64],
    [word], [byte], [real], [f64], [f32]), [char], [string], [unit] and
    ['a ref]; the datatypes of the initial basis, [bool], ['a list],
    ['a option] and [('ok, 'err) result], with their constructors [false],
    [true], [nil], [::], [NONE], [SOME], [Ok] and [Err], which typing rules
    and primitives name, so the compiler declares them as SML's initial
    basis declares [bool] and [list].  Everything else of the Basis, its
    structures and the functions that [@], [^], [o], [before] and [:=]
    name included, is Basis source (Basis). *)

val int : Types.t

val bool : Types.t

val char : Types.t

val string : Types.t

val bytes : Types.t

val bits : Types.t

val unit : Types.t

val list : Types.t -> Types.t

(** [result ok err] is [(ok, err) result]. *)
val result : Types.t -> Types.t -> Types.t

(** Binds the constructors and the type names above, and the overloaded
    primitives [~] and [abs] (Overload.named), which a binding may shadow
    as any name.  [::] is bound to no name: the operator always means it
    (Infix.meaning). *)
val environment : Env.t

(** [constructor_scheme con] is the scheme of an initial constructor. *)
val constructor_scheme : Constructor.t -> Types.scheme

(** [made_constructors datatype] is every constructor of a datatype that the
    compiler makes, with its type, in declaration order; none for a datatype
    that a program declares. *)
val made_constructors : Types.datatype -> (Constructor.t * Types.scheme) list

(** [primitive_scheme named] is the type of a named primitive: [quotI32]
    is [i32 * i32 -> i32], [i32ToU8Option] is [i32 -> u8 option], a shift
    takes a [word] count, and [boundsFault] and [unreachableFault] are
    [unit -> 'a].  A primitive on refs, arrays and vectors states its
    [local] marks, which the locality facts read it through:
    [arraySub] is [local 'a array * int -> 'a], [freeze] is
    [local 'a array -> local 'a vector], and one that takes a region marks
    its result, which lives there. *)
val primitive_scheme : Primitive.named -> Types.scheme

(** [service message] is the type of a service whose process takes messages of
    the type [message]. *)
val service : Types.t -> Types.t

(** [string * string -> bool]: the type of each of
    Primitive.text_comparisons. *)
val text_comparison_scheme : Types.scheme

(** [environment], with the structure [Primitive], whose members are the
    named primitives (Primitive.all): the environment the Basis is
    elaborated in, and only the Basis.  The environment a program is
    elaborated in extends [environment] with what the Basis binds, so a
    program that names [Primitive] gets the unbound-name diagnostic. *)
val basis_environment : Env.t

(** The structure of the primitives that the structures of the kinds of device
    are made of (Kind_structure): the named ones, and of each kind its operations
    and the type of its devices, each under a name with a dot in it. *)
val kinds_primitives : Device_kind.structure list -> Env.binding

(** [bindable name] is whether a program can give a value the name: one
    identifier that is no reserved word, no infix operator and no constructor
    of [environment]. *)
val bindable : string -> bool
