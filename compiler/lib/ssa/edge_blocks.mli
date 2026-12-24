(** Edge_blocks: blocks on the edges of a function, so work that one path alone
    needs has a place there.  Pure. *)

(** The edges of [blocks]: the blocks each goes to, and those that go to it,
    one for each edge, so that a block two cases of one switch share has
    two. *)
val edges : Ssa_ir.block array -> int list array * int list array

(** [blocks] and after them an empty one on each edge that passes nothing from
    a block with several ways to go to a block that others enter. *)
val with_edge_blocks : Ssa_ir.block array -> Ssa_ir.block array

(** [without_empty_edges count blocks] is [blocks] without those past the first
    [count] that nothing was put in. *)
val without_empty_edges : int -> Ssa_ir.block array -> Ssa_ir.block list
