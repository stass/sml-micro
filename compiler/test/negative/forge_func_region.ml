(* expect-error: Cannot create values of the private type Core_ir.func *)
(* A pass that could name a region of its choosing a function's region
   parameter, over code of its choosing, would have the build of that
   function in place rename the region to the one its call passes: an
   allocation moved from one region into another, unseen by the locality
   verdict. *)

let forged (g : Core_ir.func) (region : Core_name.region) (code : Core_ir.block) :
    Core_ir.func =
  { g with region = Some region; body = code }
