(** Bit_parse: a parse form as a decision.

    The checks of the form's layout are a tree of two-way tests and steps,
    as match compilation makes them of bit patterns, and its three arms are
    the join points the tree jumps to.  The outcome is that of the order
    rule: the fields are taken in field order, each field's presence, then
    its content, then every size, start and end check that falls due at it
    (Bit_layout_check), and the first that fails decides it.  No bit is
    read before the presence of its field is established. *)

(** What the arms take of the outcome, each as the parameters of its join
    point, in this order: the arm of [Done], the bits consumed where
    [used], then the value of each of [given], variables that the pattern
    binds; that of [Need], the least number of bits missing where
    [missing]; that of [Bad], the offset of the failed check where
    [offset], then what [reason] gives for its reason. *)
type arms = {
  used : bool;
  missing : bool;
  offset : bool;
  reason : (Types.parse_reason -> Core_ir.constant) option;
  given : Core_name.var list;
}

(** [tree names p arms] reads the front of [p]'s subject and jumps to join
    point 0 where every check passes, to 1 where the subject is too short
    to tell, and to 2 where no input that extends it matches.  A variable
    that [p] binds is computed only where it is one of [given] or a check
    reads it. *)
val tree : Core_name.supply -> Core_ir.bit_pattern -> arms -> Core_ir.tree
