(* Ssa_region: the private payloads of the SSA form's region
   instructions and exits, each made from a core region block. *)

type enter = { region : Core_name.region; limit : Core_ir.limit }

type leave = { region : Core_name.region }

type exit = { target : int; arguments : Core_ir.operand list }

let enter ({ region; limit; body = _ } : Core_ir.region_block) : enter = { region; limit }

let leave ({ region; limit = _; body = _ } : Core_ir.region_block) : leave = { region }

let exit ({ region = _; limit = _; body = _ } : Core_ir.region_block) ~target arguments : exit =
  { target; arguments }

let map_enter f ({ region; limit } : enter) : enter = { region; limit = Core_ir.map_limit f limit }

let relabel f ({ target; arguments } : exit) : exit = { target = f target; arguments }
