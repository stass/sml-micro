(** Ssa_print: the SSA form as text, for listings and tests.  The text is not an
    interface: nothing reads it back.  It prints any program, a refused one too,
    so a failure of Ssa_check can be shown with the program that broke it.
    Constants, operands and computations are spelled as Core_print spells them.

    The form, one line for each function, block, instruction, terminator
    and switch case:
    {v
    fun f.1 : (u32)
      block 0 (n.2 : u32):
        let x.3 : bool = eq@u32 n.2 0:u32
        switch x.3
          | true => block 1
          | false => block 2
      block 1 ():
        return (1:u32)
      block 2 ():
        let m.4 : u32 = sub@u32 n.2 1:u32
        jump 0 (m.4)
    v}
    A constructor case lists the payload leaves it reads by index, as
    [| Cons {0, 1} => block 3]; a tail call is [tailcall g.5 (m.4)]. *)
val program : Ssa_ir.program -> string

(** [operation names operation] is how an instruction's operation reads
    in a listing: a leaf computation as the core IR prints it, a region's
    entry as [enter region r.3 limit 256], or [limit computed n.5] where
    the program computes it, and its exit, with the results
    it gives, as [leave region r.3 giving (x.4, 1:int)]. *)
val operation : Core_print.names -> Ssa_ir.operation -> string
