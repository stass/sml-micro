(* expect-error: Unbound value Core_tree.rewrite *)
(* A rewrite of every operand of a block, its result included, writes what
   the block results in, which is making a block: lowering alone does it,
   with the authority, and no library offers it to a pass. *)

let rewritten (read : Core_ir.operand -> Core_ir.operand) (block : Core_ir.block) :
    Core_ir.block =
  Core_tree.rewrite ~keep:(fun _ -> true) read block
