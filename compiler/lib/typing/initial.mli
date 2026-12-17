(** Initial: what the compiler itself declares, the environment the Basis
    and then the program are elaborated in (Infer.program).

    The integer and float types of design 4 ([int], [i8] to [u64],
    [word], [byte], [real], [f64], [f32]), [char], [string], [unit] and
    ['a ref]; the datatypes of the initial basis, [bool], ['a list],
    ['a option] and [('ok, 'err) result], with their constructors [false],
    [true], [nil], [::], [NONE], [SOME], [Ok] and [Err], which typing rules
    and primitives name, so the compiler declares them as SML's initial
    basis declares [bool] and [list]; and the types of the Basis functions
    that [@], [^], [o], [before] and [:=] name.  Everything else of the
    Basis, its structures included, is Basis source. *)

val int : Types.t

val bool : Types.t

val char : Types.t

val string : Types.t

val unit : Types.t

val list : Types.t -> Types.t

(** Binds the constructors and the type names above.  [::] is bound to
    no name: the operator always means it (Infix.meaning). *)
val environment : Env.t

(** [constructor_scheme con] is the scheme of an initial constructor. *)
val constructor_scheme : Constructor.t -> Types.scheme

(** [basis_function_scheme ~structure ~name] is the scheme of the Basis
    function an operator names (Infix.meaning), if it is one of them. *)
val basis_function_scheme :
  structure:string -> name:string -> Types.scheme option
