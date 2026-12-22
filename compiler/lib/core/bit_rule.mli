(** Bit_rule: the fields and checks of a bit pattern that its own rule
    takes, sharing none with the other rules of its match.

    A rule's guard, or its block, takes such a field by code of its own:
    the window loads, the positions and the checks it needs. *)

(** Which fields those are.

    [Every_field]: all of them, so no test but the length's is shared.  A
    pattern's facts about its subject's length alone stay a pattern, the
    lengths it admits (Bit_test), since the match check reads the length
    exactly and a tree that knew less would keep paths no subject takes.

    [Late_fields]: those after the pattern's static fields (Bit_test), a
    last field that takes the rest of the subject excepted: a field whose
    width is read from the input, and every field after one. *)
type taken = Every_field | Late_fields

(** [rule names taken r ~body] is [r] with what [taken] says of its bit
    patterns taken by code of the rule, and so in every match inside its
    guard.  [body] stands for [r]'s block in the result, which may be that
    block with its matches compiled; [r]'s own block says what it reads of
    the patterns.

    With [Late_fields] a bit pattern names nothing for its late fields, and
    the guard of a rule that has such fields takes them, once its patterns
    match, then runs the rule's own guard.  A binder of a static field that
    a size reads is a variable of the pattern then, whether or not the rule
    reads it.

    With [Every_field] a bit pattern is replaced by its length pattern, or
    by a wildcard where it admits every length.  Where some bit pattern of a
    rule makes a further check, or the rule has a guard, the new guard loads
    and cuts, in field order, every field the rule reads, makes each check
    once the fields it reads are taken and the presence of what it reads is
    established, and then runs the rule's own guard; it stops at the first
    check that fails.  It gives the block the leaves of the fields that the
    block reads, so no field is loaded twice for one rule.  Otherwise
    nothing taken from the input can reject the rule, whose length patterns
    established the presence of every field, and its block takes the fields
    it reads before anything else.

    [names], the supply the variables of [r] come from, gives the new
    ones. *)
val rule :
  Core_name.supply -> taken -> Core_ir.rule -> body:Core_ir.block -> Core_ir.rule

(** [program names taken p] is [p] with every rule, at any depth, made so
    with its own block. *)
val program : Core_name.supply -> taken -> Core_ir.program -> Core_ir.program
