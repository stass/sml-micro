(** Combinator_expansion: the functions of the Basis structures [Option]
    and [Result] expanded where they are called, part of making the core
    program, before it is validated and before any verdict on it.

    A plain [Call] of such a function is replaced by the function's body,
    its parameters standing for the call's arguments and its results for
    the leaves the call defined; a call in that body of another such
    function is replaced by that function's body in turn, so the program
    meets the fully expanded body whether the Basis writes a combinator
    out or forwards to another function ([Option.withDefault] to [getOpt]).
    A call of a function whose expansion is already in progress stays a
    call, so a recursive function is never unfolded.  The arguments are
    operands the caller computed before the call, in the order the source
    gives, so each is evaluated once and before anything of the body.

    Then a function value that a [Fn] of the caller builds, used once, as
    an argument of such a call, is not built where every use of it left
    in the expanded body is an application: each becomes a plain [Call]
    of its code, passing the arguments and then the [Fn]'s captures, so
    the code is direct code and no closure is allocated.  With any other
    use left, as [Option.withDefault] returns its default through
    [getOpt], the [Fn] stays and builds its closure.  A code that another
    [Fn] also names keeps its closure too, since a function is entered in
    one way only.

    The expansion is part of the core program, not an optimization of
    it: the core program on which the locality verdict, [@noheap] and
    the limits of a call (Call_limits) are judged is the one with the
    combinators expanded, so the expansion has no off switch. *)

(** Which functions expand. *)
type t

(** [of_checked checked] expands the functions that the structures
    [Option] and [Result] bind in the environment the Basis leaves, each
    a [fun] of the Basis.  A function expands by its binder, not by the
    name that reaches it: a call through an alias of either structure
    expands, and a structure of either name that the program declares,
    before or after the call, neither hides the Basis's nor expands
    itself.  The bodies expanded are the Basis's, which call each other
    without recursion and stay small. *)
val of_checked : Match_check.checked -> t

(** [expands t binder]: the function [binder] declares is one [t]
    expands. *)
val expands : t -> Value_var.t -> bool

(** [program authority names combinators p] is [p] with every plain
    [Call] of a function among [combinators] expanded and the function
    values passed to them that are only applied made direct calls, as
    above; the new variables are made from [names], the supply that
    numbered [p].  An expansion writes what a block results in, so it
    takes lowering's [authority].  The functions of [p] keep their order,
    and the combinators stay, for their other uses. *)
val program :
  Core_name.authority ->
  Core_name.supply ->
  Core_name.func list ->
  Core_ir.program ->
  Core_ir.program
