(** Loops: the natural loops of a function's blocks.  A jump back goes to
    a block that dominates the one it leaves; the blocks jumped back to are
    the headers, and a header's loop is every block that reaches one of its
    jumps back without passing it.  Two jumps back to one header make one
    loop, and a loop in another is a loop of its own, whose blocks are in
    both.  A cycle that no one block enters has no header and is no loop
    here; construction makes none.  Pure. *)

type loop = {
  header : Ssa_ir.label;
  holds : bool array;  (** for each block, whether it is in the loop *)
  each_pass : bool array;
      (** for each block, whether every pass that jumps back runs it *)
}

(** [of_blocks blocks] are the loops of a validated function, by header in
    the order of the labels. *)
val of_blocks : Ssa_ir.block array -> loop list
