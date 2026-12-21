(* expect-error: Cannot create values of the private type Core_ir.placement *)
(* A pass that could write a heap placement could take an allocation out
   of the region lowering placed it in, unseen by the locality verdict. *)

let heap : Core_ir.placement = Core_ir.Heap
