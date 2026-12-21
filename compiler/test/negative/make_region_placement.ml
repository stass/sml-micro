(* expect-error: Cannot create values of the private type Core_ir.placement *)
(* A pass given the program and its regions that could write [In r] could
   place a heap allocation in a region, so that it dies with the region
   while the program still holds it. *)

let into (region : Core_name.region) (allocation : Core_ir.computation) : Core_ir.computation =
  match allocation with
  | Construct r -> Construct { r with placement = Core_ir.In region }
  | other -> other
