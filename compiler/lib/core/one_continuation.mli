(** One_continuation: which functions of a core program return to one
    place, read off the graph of calls and
    continuations of Fluet and Weeks.  Its nodes are a root, the functions
    and the continuation sites, the calls not in tail position.  The root
    has an edge to each entry of the program and each continuation site; a
    call in tail position is an edge from the function holding it to its
    callee, and any other call an edge from its continuation site to its
    callee.  A function has one continuation when a node other than the
    root dominates it.

    Construction rests on one consequence.  Let [T] be the outermost
    dominator of such a function [F] below the root: a continuation site,
    or a function the root alone dominates.  [T]'s subtree, the nodes [T]
    dominates, is reached from the root only through [T].  Every site has
    an edge from the root, so the root alone dominates it, and the subtree
    holds no site but [T] itself; so every call of [F] but [T]'s own is a
    tail call from a function in the subtree.  Following those tail calls
    back, every call of [F] returns where [T] returns: after the call [T]
    stands for, or at the return of the function [T] is.  That function,
    or the one holding the call, is [F]'s host, and a walk of
    the host's body meets [T] before any other call of [F].

    The fact is derived, never recorded: on the core program,
    for the limits of a call (Call_limits), and on the program match
    compilation leaves, for construction (Ssa_build).  Both read tail
    position by [passes_position], which holds for matches and decisions
    alike, so the two derivations agree on a program match compilation
    did not otherwise change. *)

(** [gives_exactly defined operands]: [operands] are the variables
    [defined], in their order. *)
val gives_exactly : Core_name.var list -> Core_ir.operand list -> bool

(** [passes_position ~rest binding ~result]: [binding], followed by the
    bindings [rest], is the last binding of a block whose result is
    [result], and defines exactly those leaves in their order.  In a block
    in tail position such a call is in tail position, and such a match or
    decision puts the block of each of its rules or join points in tail
    position. *)
val passes_position :
  rest:Core_ir.binding list -> Core_ir.binding -> result:Core_ir.operand list -> bool

(** How a function is built. *)
type verdict =
  | Own
      (** the root alone dominates it: a function of its own, which calls
          enter *)
  | In_place
      (** one continuation: built as blocks of the function its calls
          return to, so it is no call and has no limits *)
  | Unreached  (** no path from the root reaches it: it never runs *)

type t

(** [derive checked] is the graph of [checked]'s calls and continuations,
    with its dominators. *)
val derive : Core_check.t -> t

(** [verdict t func] is how [func], a function of the derived program, is
    built.  Any other function is a compiler error, raised as
    [Invalid_argument]. *)
val verdict : t -> Core_name.func -> verdict

(** [parent t func] is, for a function built in place, the function it
    lies in: the one that holds the site which is its continuation, or the
    function that is its continuation; [None] for any other verdict.
    Following parents from a function built in place ends at the function
    of its own that holds its code. *)
val parent : t -> Core_name.func -> Core_name.func option

(** [is_loop t func]: [func] calls itself, and outside guards only in tail
    position: its frame, entered once, serves every such call. *)
val is_loop : t -> Core_name.func -> bool
