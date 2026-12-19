(** Combinator_expansion: the functions of the Basis structures [Option]
    and [Result] expanded where they are called, part of making the core
    program, before it is validated and before any verdict on it.

    A plain [Call] of such a function is replaced by the function's body,
    its parameters standing for the call's arguments and its results for
    the leaves the call defined; a call in that body of another such
    function is replaced by that function's body in turn, so the program
    meets the fully expanded body whether the Basis writes a combinator
    out or forwards to another function ([Option.bind] to [mapPartial]).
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

    The off switch [Keep_calls] leaves every call a call and every [Fn]
    built; the differential test runs both.  The expansion is part of
    the core program, not an optimization of it: a combinator expanded
    everywhere is reached by no call, so under the off switch the
    verdict on the limits of a call (Call_limits) can refuse a call of
    one that the expansion compiles, as [getOpt] at a pair of twelve
    words; the differential test reads such a refusal as no verdict. *)

type switch = Expand | Keep_calls

(** Which functions expand, and whether any does. *)
type t

(** [of_checked switch checked] expands, under [switch], the functions
    that the structures [Option] and [Result] bind in the environment
    [checked] leaves, each a [fun] of the Basis: a program's own
    structure of either name is not expanded, so the bodies expanded are
    the Basis's, which call each other without recursion and stay
    small. *)
val of_checked : switch -> Match_check.checked -> t

(** [expands t binder]: the function [binder] declares is one [t]
    expands. *)
val expands : t -> Value_var.t -> bool

(** [program t names combinators p] is [p] with every plain [Call] of a
    function among [combinators] expanded and the function values
    passed to them that are only applied made direct calls, as above;
    the new variables are made from [names], the supply that numbered
    [p].  [p] unchanged under [Keep_calls].  The functions of [p] keep
    their order, and the combinators stay, for their other uses. *)
val program :
  t -> Core_name.supply -> Core_name.func list -> Core_ir.program -> Core_ir.program
