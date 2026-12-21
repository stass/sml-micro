(* expect-error: Cannot create values of the private type Core_ir.placement *)
(* A pass that could write a heap placement could take an allocation out
   of the region lowering placed it in, unseen by the locality verdict. *)

let to_heap (allocation : Core_ir.computation) : Core_ir.computation =
  match allocation with
  | New_ref r -> New_ref { r with placement = Core_ir.Heap }
  | other -> other
