(* expect-error: This extra argument is not expected *)
(* A caller that renamed the reads inside a copy could point a read at
   another definition than the one the block reads.  The copy takes no
   renaming of the reads inside it: it renames the variables it defines
   itself, and its caller says only what stands for a variable the block
   reads from outside it. *)

let copy names (block : Core_ir.block) (rename : Core_ir.operand -> Core_ir.operand) :
    Core_ir.block =
  Core_ir.copy_block names block ~operand:rename
    ~free:(fun var -> Core_ir.Var var)
    ~step:ignore
