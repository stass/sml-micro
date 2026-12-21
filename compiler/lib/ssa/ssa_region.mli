(** Ssa_region: the payloads of the SSA form's region instructions
    (Ssa_ir's [Enter_region] and [Leave_region]).  They are private, and
    each is made only from a core region block, which only lowering makes or
    a copy of one: a pass reads them and replaces the operands they read,
    and the region stays with its instruction, so no pass opens or leaves
    a region of its choosing around code. *)

type enter = private { region : Core_name.region; limit : Core_ir.limit }

type leave = private { region : Core_name.region; results : Core_ir.operand list }

(** [enter b]: the opening of the region block [b]'s region, with [b]'s
    limit. *)
val enter : Core_ir.region_block -> enter

(** [leave b results]: the leaving of the region block [b]'s region, which
    gives [results]. *)
val leave : Core_ir.region_block -> Core_ir.operand list -> leave

(** [map_enter f e]: [e] with the operand its limit reads replaced by [f]
    of it. *)
val map_enter : (Core_ir.operand -> Core_ir.operand) -> enter -> enter

(** [map_leave f l]: [l] with each of its results replaced by [f] of it. *)
val map_leave : (Core_ir.operand -> Core_ir.operand) -> leave -> leave
