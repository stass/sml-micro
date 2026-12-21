(* expect-error: This extra argument is not expected *)
(* A copy of a region block whose caller renamed the reads inside it could
   point a read at another definition, a value of the copied region
   returned through the copy's result.  The copy renames its own
   variables; its caller says only what stands for a free one. *)

let copy names (block : Core_ir.block) (rename : Core_ir.operand -> Core_ir.operand) :
    Core_ir.block =
  Core_ir.copy_block names block ~operand:rename
    ~free:(fun var -> Core_ir.Var var)
    ~step:ignore
