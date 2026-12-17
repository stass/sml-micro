(** The SSA form (design 8, "SSA and slots"): the program of design 8
    step 4, a graph of basic blocks built from the core program that match
    compilation leaves.  It names no slot, instruction or encoding.

    Its values are the core IR's variables (Core_name) and its operands
    the core IR's operands, so it adds no new kind of value and no copy: a
    value passed on is an operand.  A join takes block parameters, not phi
    nodes, and every edge into a block passes exactly that block's
    parameters: the entry of the function passes its arguments to the
    first block, a jump passes its arguments, a constructor case passes
    the payload leaves it reads, and a value case or a default passes
    nothing.  Every value has one definition, a block's parameter or an
    instruction's result, which dominates its every use.  These
    invariants, and that every operand is at its type, are stated and
    checked by Ssa_check; nothing else may assume them of a program
    Ssa_check has not accepted. *)

(** A block of the function, by its place in the function's blocks, from
    0; block 0 is the entry. *)
type label = int

(** An instruction defines [defined] by one leaf computation of the core
    IR: an operation, an integer operation, a conversion, a direct call or
    a constructor (Ssa_check refuses a match, a decision or a fault here:
    a fault is a terminator).  [span] locates it in the source. *)
type instruction = {
  defined : Core_name.var list;
  computation : Core_ir.computation;
  span : Span.t;
}

type case =
  | Value_case of { value : Core_ir.constant; target : label }
      (** a scalar subject equal to [value]; the edge passes nothing *)
  | Constructor_case of {
      constructor : Core_ir.constructor;
      fields : int list;
      target : label;
    }
      (** a datatype subject built by [constructor]: the edge passes the
          payload leaves at [fields] (indexes from 0, ascending), which
          are [target]'s parameters in order *)

type terminator =
  | Jump of { target : label; arguments : Core_ir.operand list }
  | Switch of {
      subject : Core_ir.operand;
      cases : case list;
      default : label option;
    }
      (** the case naming the subject's value, or [default] when none
          does.  The cases are distinct; [default] is absent only when
          they name every value of a [bool] or a datatype instance. *)
  | Return of Core_ir.operand list  (** the function's result leaves *)
  | Tail_call of { callee : Core_name.func; arguments : Core_ir.operand list }
      (** the callee continues in place of the function, and its results
          are the function's *)
  | Fault of Core_ir.fault  (** ends the process with the language fault *)

(** A block: its parameters, its instructions in the order they run, then
    its terminator, which [span] locates. *)
type block = {
  parameters : Core_name.var list;
  instructions : instruction list;
  terminator : terminator;
  span : Span.t;
}

(** A function: its blocks, the first of which is the entry, whose
    parameters are the function's; and the types of its result leaves. *)
type func = {
  name : Core_name.func;
  results : Core_type.leaf list;
  blocks : block list;
}

type program = {
  datatypes : Core_ir.datatype_declaration list;
  functions : func list;
}
