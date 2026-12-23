(** Narrowing: the [i64] values that an [int] serves for, computed as
    [int]s.

    A value is one where its number is in [int]'s range, what it is
    computed from are such values or numbers of shorter types, and every
    reader can read an [int].  One [i64] operation then becomes one [int]
    operation, and none is added.  Known_ranges finds the numbers; this
    module, its one caller's second step, only the values that agree.
    Pure, but for the names it numbers. *)

(** What the ranges allow.  [widened]: each [i64] that is a shorter type's
    number, in [int]'s range.  [narrow]: the result of each operation,
    comparison and conversion that reads [i64]s and gives the same from the
    same numbers as [int]s, its operands in [int]'s range, and its result
    too where that is an [i64]. *)
type able = { widened : Number_work.Var_set.t; narrow : Number_work.Var_set.t }

type narrowed = {
  blocks : Ssa_ir.block array;
      (** with the values made [int]s defined, and those of [widened]
          defined at both types, for Known_ranges to drop the one that
          nothing reads *)
  same : Core_ir.operand Number_work.Var_map.t;
      (** what to read in place of each value no longer defined *)
  made : (Core_name.var * Core_name.var) list;
      (** each new [int], with the [i64] it is the number of *)
}

(** [blocks names able blocks]: every block of [blocks] is reached from the
    first. *)
val blocks : Core_name.supply -> able -> Ssa_ir.block array -> narrowed
