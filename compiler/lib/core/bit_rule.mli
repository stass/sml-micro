(** Bit_rule: each rule makes the checks of its bit patterns itself,
    sharing none with the other rules of its match.

    Of a bit pattern's checks, those that are facts about its subject's
    length alone stay a pattern, the lengths it admits (Bit_test), since
    the match check reads the length exactly and a tree that knew less
    would keep paths no subject takes.  The rest, with the window loads
    and the positions they need, become code of the rule. *)

(** [program names p] is [p] with each bit pattern of each rule, at any
    depth, replaced by its length pattern, or by a wildcard where it
    admits every length.

    Where some bit pattern of a rule makes a further check, or the rule
    has a guard, the new guard loads and cuts, in field order, every field
    the rule reads, makes each check once the fields it reads are taken
    and the presence of what it reads is established, and then runs the
    rule's own guard; it stops at the first check that fails.  It gives
    the block the leaves of the fields that the block reads, so no field
    is loaded twice for one rule.  Otherwise nothing taken from the input
    can reject the rule, whose length patterns established the presence of
    every field, and its block takes the fields it reads before anything
    else.

    [names], the supply the variables of [p] come from, gives the new
    ones. *)
val program : Core_name.supply -> Core_ir.program -> Core_ir.program
