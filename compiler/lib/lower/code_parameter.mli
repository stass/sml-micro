(** Code_parameter: the parameters of a function that can be given code.

    A function parameter that its function only applies, or passes on in its
    own place when it calls itself, needs no closure: a call that writes a
    [fn] there can give the [fn]'s code, and the function calls it directly.
    Which parameters those are is read from the text of the one function that
    declares them. *)

(** Where a value stands among the arguments of a call: in the argument
    [argument], counted from 0, under the component [components] names of
    each tuple or record in turn, outermost first. *)
type position = { argument : int; components : int list }

(** A parameter that takes code: where it stands, and the name each clause
    gives it, none for a clause that binds it to a wildcard. *)
type t = { position : position; names : Value_var.t list }

(** [of_function captures binding]: the parameters of [binding], a [fun]
    declared inside no function, that take code, in order.  Each has a
    function type in the declaration, not through a type variable; every
    clause binds it to one name alone or to a wildcard; every use of that
    name in the function's text, nested code included, applies it or passes
    it on ([passed_on]) in a call of the function with all its arguments; no
    [fn] written with [at] captures it ([captures]), since such a [fn]'s
    object would hold what the code captures in place of one reference; and
    each of those calls that passes on any parameter so used passes this one
    on, so that one call passes on all of the parameters listed or none. *)
val of_function : Captures.t -> Typed_tree.function_binding -> t list

(** [written_at position arguments]: the expression that a call writes at
    [position] of its arguments [arguments], read through the tuples and
    records it writes; none where it writes no tuple or record on the way. *)
val written_at : position -> Typed_tree.exp list -> Typed_tree.exp option

(** [passed_on parameter arguments]: the expression by which a call with
    [arguments] writes a name of [parameter] at the parameter's own position,
    if it does.  [parameter] is one of the function called, so the call
    is one that the function makes of itself. *)
val passed_on : t -> Typed_tree.exp list -> Typed_tree.exp option

(** [leaves_before span position ~count types]: the leaves that stand before
    [position] in the parameters, of the types [types], of a function
    declared at [span], [count] giving the leaves of a type. *)
val leaves_before :
  Span.t -> position -> count:(Types.t -> int) -> Types.t list -> int
