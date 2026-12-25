(** Function_values: what each function value of a core program can be, and
    which of them a function may call while it runs.

    A value here is a variable of function type, a constant closure where it
    is used, what the calls through a value pass at one position, or
    everything of a type.  A value has sources, and is on every path what one
    of them is: the closure of the [Fn] that builds it; the arguments that the
    calls of a function give a parameter, by its name or through a value that
    can hold its code; what the [Fn]s of a closure code capture for a captured
    one; the subject a pattern names, or the result of each rule or of the
    region block that it is the result of.  Any other value, a call's result
    or what an object held, has an unknown origin, and so has a parameter of
    an entry: it may be a closure of every closure code of its type
    ([Core_check.closure_type]), and of no other, since the program is
    validated.  So a computation the walk knows no source for gives a value
    that can be anything of its type.

    A function calls a value of its own where it calls through it, passes it
    to a function that calls that parameter, passes it to a function value
    that can hold a code that does, or captures it in a closure that it calls
    and whose code calls the captured parameter.  What a function stores or
    returns it does not call: whoever takes it out calls a value of unknown
    origin. *)

type t

(** A value of one program's [t]. *)
type value

(** A call of [callee], made by the binding at [span]. *)
type call = { callee : Core_name.func; span : Span.t }

type source =
  | Code of Core_name.func  (** a closure of this code, built where the value is defined *)
  | Anything_of of value  (** an unknown origin: everything of the value's type, itself a value *)
  | Value of value

val read : Core_check.t -> t

(** Every value, in the order of [number], which counts them from 0. *)
val values : t -> value list

val number : value -> int
val sources : value -> source list

(** The function in whose body the value is defined; [None] for a parameter,
    for what calls through a value pass and for everything of a type. *)
val defined_in : value -> Core_name.func option

(** The value of a variable of function type that the program uses. *)
val of_variable : t -> Core_name.var -> value option

(** The parameters of a function that are values, its own and then the
    captured ones. *)
type parameters = { own : value list; captured : value list }

val parameters : t -> Core_name.func -> parameters

(** [called t value]: how many calls lead from the function that has [value]
    to the one that enters what it holds, by a shortest way; [None] where that
    function calls it on no path. *)
val called : t -> value -> int option

(** [route t value], where [called t value] is there: those calls, each made
    in the function the one before it enters.  There can be more of them than a
    program could list, as a chain can go through one function again and again,
    so they are made one by one as they are read. *)
val route : t -> value -> call Seq.t

(** Where the function that the last call of [route t value] enters calls what
    [value] holds. *)
val entered_at : t -> value -> Span.t

(** Every call that names the function it enters, with the function that makes
    it, in the order of the program. *)
val named_calls : t -> (Core_name.func * call) list

(** The value that each scoped call gives its operation as the callback. *)
val lent_to : t -> (Device_kind.call * value) list

(** [held t values]: every closure code that some of [values] can hold a
    closure of, each once. *)
val held : t -> value list -> Core_name.func list

(** The values, the links between them and the derivations that settling
    [called] took, for the counting tests.  Each call, each function value that
    a call passes, a closure captures or a rule gives, and each closure code
    adds a fixed number; a call through a value that passes it a function value
    adds one more for each value and code that the first can be. *)
val steps : t -> int
