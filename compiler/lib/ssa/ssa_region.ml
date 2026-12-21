(* Ssa_region: the private payloads of the SSA form's region
   instructions, each made from a core region block. *)

type enter = { region : Core_name.region; limit : Core_ir.limit }

type leave = { region : Core_name.region; results : Core_ir.operand list }

let enter ({ region; limit; body = _ } : Core_ir.region_block) : enter = { region; limit }

let leave ({ region; limit = _; body = _ } : Core_ir.region_block) results : leave =
  { region; results }

let map_enter f ({ region; limit } : enter) : enter = { region; limit = Core_ir.map_limit f limit }

let map_leave f ({ region; results } : leave) : leave = { region; results = List.map f results }
