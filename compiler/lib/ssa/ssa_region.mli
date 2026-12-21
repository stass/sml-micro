(** Ssa_region: the payloads of the SSA form's region instructions
    (Ssa_ir's [Enter_region] and [Leave_region]) and of its region exits
    (Ssa_ir's [Exit]).  They are private, and each is made only from a
    core region block, which only lowering makes or a copy of one: a pass
    reads them and replaces the operand an opening's limit reads, and the
    region stays with its instruction, so no pass opens or leaves a region
    of its choosing around code.  An exit passes what the region block's
    body gives, and a pass may send it to another block but has no way to
    change what it passes, so what reaches a region's leave is what SSA
    building passed it. *)

type enter = private { region : Core_name.region; limit : Core_ir.limit }

(** A leave gives its block's parameters, in order, which only exits pass
    (Ssa_check's [Exits]). *)
type leave = private { region : Core_name.region }

(** An exit goes to the block labeled [target] (an Ssa_ir.label), which
    leaves the region, and passes [arguments] as its parameters. *)
type exit = private { target : int; arguments : Core_ir.operand list }

(** [enter b]: the opening of the region block [b]'s region, with [b]'s
    limit. *)
val enter : Core_ir.region_block -> enter

(** [leave b]: the leaving of the region block [b]'s region. *)
val leave : Core_ir.region_block -> leave

(** [exit b ~target arguments]: an end of the region block [b]'s body,
    which gives [arguments] to the block [target] that leaves [b]'s
    region. *)
val exit : Core_ir.region_block -> target:int -> Core_ir.operand list -> exit

(** [map_enter f e]: [e] with the operand its limit reads replaced by [f]
    of it. *)
val map_enter : (Core_ir.operand -> Core_ir.operand) -> enter -> enter

(** [relabel f x]: [x] going to the block [f] labels its target, passing
    what [x] passes. *)
val relabel : (int -> int) -> exit -> exit
