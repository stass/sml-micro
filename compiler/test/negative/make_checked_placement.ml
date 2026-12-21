(* expect-error: Cannot create values of the private type Core_ir.array_placement *)
(* A pass that could write a checked placement could choose a region for a
   new array, as for any other placement. *)

let checked (region : Core_name.region) = Core_ir.Checked region
