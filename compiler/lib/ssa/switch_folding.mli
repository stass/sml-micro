(** Switch_folding: the switches of a checked SSA program on an integer,
    [bool], character or datatype constant that a jump already knows, or on a negated
    comparison, folded away, so a negation before a branch costs no
    instruction where the program has one of the two shapes below.

    Two rewrites, each on a variable that one switch reads and nothing
    else does:

    - Known case through a join: a jump passing an integer, [bool],
      character or datatype constant to a block that
      runs no instruction and switches on its one parameter goes straight
      to the block that switch sends the constant to.  A contified [not]
      builds its [bool] so, one block passing [true] and one [false] to
      the block that tests it.  The skipped block defines nothing else, so
      every value the new target reads is defined above it, on every path
      into the jump too.  The constructor of a datatype constant that is an
      object of the image is the object's.  A case that takes payload leaves
      keeps its switch.  Blocks no edge reaches any more are dropped and
      the rest renumbered in order, the entry staying block 0.
    - A comparison in its plain form: a switch on a [<=], [>=] or [<>]
      switches on the [>], [<] or [=] of the same operands, each [bool]
      case naming the other value.  A float comparison is kept: with a
      NaN operand [a >= b] and [not (a < b)] differ.

    No instruction is added, removed or reordered other than a comparison
    replaced by its complement, so every effect happens as before.  A join
    the rewrites leave with one incoming edge loses the parameters that
    became trivial (Trivial_parameters), as construction leaves none.  A
    jump to a block that runs nothing and that no other edge enters then
    becomes that block's terminator, so a comparison and the switch a [not]
    put in the next block are in one, where Branch_fusion looks for them.
    Two blocks that both run something stay two, since the allocations of
    one block are reserved together.

    The input is a checker verdict, so the pass relies on one definition,
    exact edges, dominance and labels in range only where Ssa_check has
    stated them, and the folded program is checked again before it is
    returned.  The off switch [Keep_switches] returns the verdict it is
    given; the differential test runs both. *)

(** [read_once func] tells of each variable whether [func] reads it exactly
    once, in an instruction or a terminator, as an argument of a jump to
    a parameter nothing reads included. *)
val read_once : Ssa_ir.func -> Core_name.var -> bool

(** The blocks a terminator goes to, in its order, one named twice twice. *)
val successors : Ssa_ir.terminator -> Ssa_ir.label list

(** [scalar_target constant cases default]: the block a switch with these
    value cases goes to where its subject is [constant], an integer, a [bool]
    or a character; [None] where no case names it and there is no default. *)
val scalar_target :
  Core_ir.constant -> Ssa_ir.case list -> Ssa_ir.label option -> Ssa_ir.label option

(** [func] without the blocks its entry does not reach, the others
    renumbered in their order. *)
val reachable_only : Ssa_ir.func -> Ssa_ir.func

(** What a pass that removes edges leaves to do: [reachable_only], the
    trivial parameters of its joins removed, and each jump to a block that
    runs nothing and that nothing else enters replaced by that block's
    terminator. *)
val tidied : Ssa_ir.func -> Ssa_ir.func

(** [relabeled label_of terminator]: [terminator] with each block it names
    replaced by [label_of] of it. *)
val relabeled : (Ssa_ir.label -> Ssa_ir.label) -> Ssa_ir.terminator -> Ssa_ir.terminator

type switch = Fold | Keep_switches

(** [program switch checked]: under [Fold], the program [checked] holds
    with its switches folded as above, checked again, or the first
    invariant the folded program breaks (a compiler error); under
    [Keep_switches], [checked] itself.  Pure. *)
val program : switch -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
