(** Number_work: what the instructions of the SSA form do with integers, as
    the pass of known ranges reads and writes it (Known_ranges, Narrowing).
    Pure. *)

module Var_map : Map.S with type key = Core_name.var
module Var_set : Set.S with type elt = Core_name.var

(** The integer type a leaf's values are numbers of: a [char] is a [u8]. *)
val integer_of : Core_type.leaf -> Types.integer option

type operation =
  | Checked of Infix.arithmetic
  | Bitwise of Core_ir.integer_operation

type work =
  | Calculation of {
      result : Core_name.var;
      operation : operation;
      at : Types.integer;
      left : Core_ir.operand;
      right : Core_ir.operand;
    }
  | Comparison of {
      result : Core_name.var;
      operation : Infix.operation;
      at : Types.integer;
      left : Core_ir.operand;
      right : Core_ir.operand;
    }
  | Conversion of {
      result : Core_name.var;
      from : Core_type.leaf * Types.integer;
      into : Core_type.leaf * Types.integer;
          (** each type, and that of its numbers *)
      misfit : Core_ir.misfit;
      operand : Core_ir.operand;
    }
  | Bits of { result : Core_name.var; count : int }
      (** an unsigned number of so many bits, whatever its operands are *)
  | Field_check of {
      at : Types.integer;
      field : Types.integer_form;
      operand : Core_ir.operand;
    }
  | Other  (** no work on integers that a range decides *)

val work : Ssa_ir.instruction -> work

(** The computation of an operation at a type: what a [Calculation] is
    read from. *)
val calculation :
  operation ->
  Types.integer ->
  Core_ir.operand ->
  Core_ir.operand ->
  Core_ir.computation

(** Whether the right operand counts bits, a [u32] at every type. *)
val counts : operation -> bool

(** Whether a right operand of 0 is a fault. *)
val divides : operation -> bool

(** Whether a result outside the type is a fault. *)
val faults : operation -> Types.integer -> bool

val integer_constant : Types.integer -> Exact.t -> Core_ir.operand

(** The number an operand is, where it is an integer constant. *)
val constant : Core_ir.operand -> Exact.t option

val variables : Core_ir.operand list -> Core_name.var list

(** The operands an operation reads, in no order.  A region's leave reads
    its block's parameters, which it does not name. *)
val operands : Ssa_ir.operation -> Core_ir.operand list
