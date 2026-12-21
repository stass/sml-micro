(* expect-error: This pattern matches values of type Core_ir.block *)
(* A pass that could rebuild a region block around a body of its choosing
   could split it: the head kept in the block, its result a value of the
   block's region, and the tail after the block reading that value once
   the region is left; or return such a value through the block's result
   with no region operand changed.  A pass rewrites a block's bindings
   only, and what the block results in stays as lowering wrote it. *)

let split (head : Core_ir.binding list) (value : Core_ir.operand)
    (computation : Core_ir.computation) : Core_ir.computation =
  Core_ir.map_sub_blocks
    (fun (body : Core_ir.block) -> { body with bindings = head; result = [ value ] })
    computation
