(** Initial: what a program sees before its first declaration.

    This is the minimal environment the core rules need: the integer and
    float types of design 4 ([int], [i8] to [u64], [word], [byte],
    [real], [f64], [f32]), [bool], [char], [string], ['a list] and
    ['a ref]; the constructors [false], [true], [nil] and [::]; and the
    types of the Basis functions that [@], [^], [o], [before] and [:=]
    name.  The initial basis of the
    Basis library replaces it, with these declared as Basis code where
    they are datatypes and functions. *)

val int : Types.t

val bool : Types.t

val char : Types.t

val string : Types.t

val unit : Types.t

val list : Types.t -> Types.t

(** Binds the values [false], [true] and [nil], and the integer and float
    types, [bool], [char], [string], [list], [ref] and [unit]. *)
val environment : Env.t

(** [constructor_scheme con] is the scheme of an initial constructor. *)
val constructor_scheme : Constructor.t -> Types.scheme

(** [basis_function_scheme ~structure ~name] is the scheme of the Basis
    function an operator names (Infix.meaning), if it is one of them. *)
val basis_function_scheme :
  structure:string -> name:string -> Types.scheme option
