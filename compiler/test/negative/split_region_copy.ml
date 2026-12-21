(* expect-error: Cannot create values of the private type Core_ir.region_block *)
(* The copy of a region block takes no body from its caller, and its
   region block cannot be rebuilt around another body by record update. *)

let split names (block : Core_ir.block) (own : Core_ir.block) : Core_ir.binding list =
  let copied =
    Core_ir.copy_block names block ~free:(fun var -> Core_ir.Var var) ~step:ignore
  in
  List.map
    (fun (binding : Core_ir.binding) ->
      match binding.computation with
      | Region_block copy -> { binding with computation = Region_block { copy with body = own } }
      | _ -> binding)
    copied.bindings
