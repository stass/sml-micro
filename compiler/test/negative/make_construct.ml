(* expect-error: This function application is partial *)
(* The sealed equivalent of moving a placement: making the operation anew
   from another's placement takes the authority, which a pass does not
   hold. *)

let moved (from : Core_ir.fn) (c : Core_ir.construct) : Core_ir.computation =
  Core_ir.construct ~constructor:c.constructor ~placement:from.placement
    ~payload:c.payload
