(* expect-error: Cannot create values of the private type Core_ir.call *)
(* A pass that could write the region a call passes could hand a callee a
   region other than the one open at the call, or none where it takes
   one, unseen by the locality verdict. *)

let passing (region : Core_name.region) (computation : Core_ir.computation) :
    Core_ir.computation =
  match computation with
  | Call c -> Call { c with region = Some region }
  | other -> other
