(* expect-error: Cannot create values of the private type Core_ir.construct *)
(* A pass that could give one operation the placement of another could put
   the region placement of a closure on a heap allocation of the same
   block, which then dies with the region while the program still holds
   it; the region stack accepts it, since the region is the innermost
   one open there. *)

let moved (from : Core_ir.computation) (into : Core_ir.computation) :
    Core_ir.computation =
  match (from, into) with
  | Fn f, Construct c -> Construct { c with placement = f.placement }
  | _, other -> other
