(* Loop_entry: values that a loop is entered with (see the interface). *)

let only_jumps_enter (blocks : Ssa_ir.block array) header =
  Array.for_all
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Jump _ -> true
      | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          not (List.mem header (Liveness.successors block.terminator)))
    blocks

(* [blocks] behind a new entry, which takes what the function is given and
   jumps to the old one, each old label one greater. *)
let behind_an_entry names (blocks : Ssa_ir.block array) =
  let entry = blocks.(0) in
  let given =
    List.map
      (fun var ->
        Core_name.var names (Core_name.var_name var) (Core_name.var_type var)
          (Core_name.var_span var))
      entry.parameters
  in
  let jump : Ssa_ir.terminator =
    Jump { target = 1; arguments = List.map (fun var -> Core_ir.Var var) given }
  in
  Array.append
    [| { entry with parameters = given; instructions = []; terminator = jump } |]
    (Array.map
       (fun (block : Ssa_ir.block) ->
         { block with terminator = Switch_folding.relabeled succ block.terminator })
       blocks)

let pass ({ header; holds; each_pass = _ } : Loops.loop) ~held constant
    (blocks : Ssa_ir.block array) =
  Array.mapi
    (fun label (block : Ssa_ir.block) ->
      let block =
        if label = header then { block with parameters = block.parameters @ [ held ] } else block
      in
      match block.terminator with
      | Jump { target; arguments } when target = header ->
          let passed = if holds.(label) then Core_ir.Var held else constant in
          { block with terminator = Jump { target; arguments = arguments @ [ passed ] } }
      | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          block)
    blocks
