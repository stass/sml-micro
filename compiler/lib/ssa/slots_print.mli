(** Slots_print: an SSA program with its slots as text, for listings and
    tests (design 8, "SSA and slots").  The text is not an interface:
    nothing reads it back.  It prints an assignment Slots_check refused
    too, so a failure can be shown with what broke it; where the two
    disagree in shape it prints the part they share.

    The form, one line for each function, block, move, instruction and
    terminator; a value is written with its first slot as [n.3@0], one of
    no words without one:
    {v
    fun sum.1 : frame 4
      block 0 (n.3@0, acc.4@1):
        move 2 <- 0:int.0
        let t.5@2 = eq@int n.3 0:int
        switch t.5
      block 1 ():
        return 1 x1
      block 2 ():
        move 2 <- 0
        move 3 <- 1:int.0
        let t.6@2 = sub@int n.3 1:int scratch 3 x1
        let t.7@1 = add@int acc.4 n.3
        move 0 <- 2
        jump 0
    v}
    A computation lists the moves that place its selection's parts at its
    result's place and load its scratch constants, then the computation
    with its scratch words, if any, as [scratch 3 x1]; a switch that
    compares its subject with constants its scratch words likewise.
    A call lists the moves into its window, then the call with its record
    slot and the root map of its continuation, as
    [let r.6@4 = call g.2 (x.3) record 3 roots {}]; a collection point its
    root map, as [roots {0, 2}] (a reservation's on its own line, a
    collecting step's after its computation); a return and a tail call the first slot
    and the count of words they move, as [return 4 x2]. *)
val program : Ssa_ir.program -> Slots_ir.program -> string
