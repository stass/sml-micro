(** The SSA form: a graph of basic blocks built from the core program that
    match compilation leaves.  It names no slot, instruction or encoding.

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

(** What an instruction does.  [Compute] is one leaf computation of the
    core IR: an operation, an integer operation, a conversion, a direct
    call (with an environment where its callee is closure code), a closure
    allocation ([Fn]), a call through a function value, a constructor or
    an operation on an object (Ssa_check refuses a match, a decision, a
    region block or a fault here: a fault is a terminator).  [Enter_region]
    opens [region] with a ceiling of [limit] bytes, which is from then on
    the innermost open region (it reads the limit's operand where the
    program computes the limit), and [Leave_region] leaves [region], the
    innermost one, releasing every object placed in it, and gives its
    block's parameters as the values its instruction defines, one for
    each, in order: a region block of the core IR is the one, its body,
    then the other.  Every end of the body is an [Exit] to the block the
    leave heads, which passes it the leaves the body gives, read where the
    region is still open; the leave names them afresh once it is left, so
    no use after the exit names a value defined while the region was
    open.  That no leave given references an object of the region left is
    the locality verdict's, given on the region block's result, and an
    exit keeps it: only a core region block makes one, and no pass changes
    what it passes (Ssa_region).  A region has no value at run time: an allocation placed in a region is
    placed in the innermost one open, and a call that passes a region
    passes nothing,
    since the region it passes is the innermost one open at the call and
    so at the callee's entry.  So a region stays a name here, and
    Ssa_check holds every placement, passed region and exit to naming the
    innermost open region (its [Region_stack]).  Only a core region block
    makes an [Enter_region], a [Leave_region] or an [Exit] (Ssa_region). *)
type operation =
  | Compute of Core_ir.computation
  | Load_field of { subject : Core_name.var; constructor : Core_ir.constructor; field : int }
      (** the payload leaf [field] (from 0) of the object [subject], which
          [constructor], a constructor whose payload is in its object,
          built: the leaf a constructor case's edge would pass, read here
          instead.  It stands only where [constructor] is known to have
          built [subject] (Ssa_check), so it cannot fault, and the leaf is
          no flat ref, so no program can change what it reads.  Only
          Sinking makes one. *)
  | Read_flat of { subject : Core_name.var; constructor : Core_ir.constructor; field : int }
      (** the contents of the flat ref ([flat_refs]) at payload leaf [field]
          of the object [subject], which [constructor] is known to have built,
          as for a load: what the last write there gave it.  It cannot fault.
          Only Flat_refs makes one. *)
  | Write_flat of {
      subject : Core_name.var;
      constructor : Core_ir.constructor;
      field : int;
      value : Core_ir.operand;
    }
      (** writes [value] to that flat ref.  It cannot fault.  Only Flat_refs
          makes one. *)
  | Enter_region of Ssa_region.enter
  | Leave_region of Ssa_region.leave

(** An instruction defines [defined] by [operation]; [place] is
    where the source writes it. *)
type instruction = {
  defined : Core_name.var list;
  operation : operation;
  place : Place.t;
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

type comparison = {
  operation : Infix.operation;  (** an equality or an ordering *)
  at : Core_type.leaf;
  left : Core_ir.operand;
  right : Core_ir.operand;
  place : Place.t;  (** of the source's test *)
}
(** The test of a [Compare_branch]: [left] and [right], values of type
    [at], compared as an operation of the core IR compares them. *)

type terminator =
  | Jump of { target : label; arguments : Core_ir.operand list }
  | Exit of Ssa_region.exit
      (** a jump that ends a region block's body: it goes to the block
          that leaves the region, which nothing else enters, and passes
          that block's parameters, the leaves the body gives *)
  | Switch of {
      subject : Core_ir.operand;
      cases : case list;
      default : label option;
    }
      (** the case naming the subject's value, or [default] when none
          does.  The cases are distinct; [default] is absent only when
          they name every value of a [bool] or a datatype instance. *)
  | Compare_branch of { comparison : comparison; holds : label; fails : label }
      (** [holds] when the comparison holds, else [fails].  It is a switch
          on the [bool] a comparison gives, without that value: only
          Branch_fusion makes one, for a comparison the compare-and-branch
          instructions compute. *)
  | Return of Core_ir.operand list  (** the function's result leaves *)
  | Tail_call of { callee : Core_name.func; arguments : Core_ir.operand list }
      (** the callee, direct code, continues in place of the function, and
          its results are the function's *)
  | Tail_call_with_environment of {
      callee : Core_name.func;
      environment : Core_ir.operand;
      arguments : Core_ir.operand list;
    }
      (** the callee, closure code, continues in place of the function
          with the closure [environment], a closure of [callee] as the
          core IR's [Call_with_environment] has it, and its own
          parameters [arguments]; its results are the function's *)
  | Tail_call_value of { callee : Core_ir.operand; arguments : Core_ir.operand list }
      (** the code of the function value [callee] continues in place of
          the function, with the closure and the leaves of the value's
          parameter types; the value's results are the function's *)
  | Fault of Core_ir.fault  (** ends the process with the language fault *)

(** A block: its parameters, its instructions in the order they run, then
    its terminator, at [place] in the source. *)
type block = {
  parameters : Core_name.var list;
  instructions : instruction list;
  terminator : terminator;
  place : Place.t;
}

(** How a function is entered: its role in the core program
    (Core_check.role). *)
type role =
  | Direct
      (** by a call that names it and passes all its parameters, which are
          its entry block's *)
  | Closure of { captures : Core_name.var list }
      (** only with a closure of itself: by a call through a function
          value, or by a call that names it and passes a closure of it as
          its environment.  Its entry block's parameters are its own
          parameters; [captures] are its captured ones, which it reads
          from the closure's fields on entry, in order, before its entry
          block runs, so they are defined in every block.  No edge enters
          its entry block, which would skip those reads (Ssa_check's
          [One_entry]). *)

(** A function: its role, its blocks, the first of which is the entry,
    whose parameters are the function's own; and the types of its result
    leaves. *)
type func = {
  name : Core_name.func;
  role : role;
  results : Core_type.leaf list;
  marks : Core_type.marks;
      (** of its own parameters and its results, as the core program's
          function has them *)
  region : Core_name.region option;
      (** the core program's function's region parameter, which its type
          says and no leaf stands for: the innermost open region at its
          entry *)
  blocks : block list;
}

(** The payload leaf [field] (from 0) of [constructor], declared a ref, whose
    contents stand in its place in every object of the constructor: a flat
    ref.  The leaf has the type of the contents wherever the program names it,
    and only [Read_flat] and [Write_flat] name it: no edge passes it, since a
    write can change it. *)
type flat_ref = { constructor : Core_ir.constructor; field : int }

(** [objects] are the core program's constant objects, as it orders them.
    There are flat refs only after Flat_refs. *)
type program = {
  datatypes : Core_ir.datatype_declaration list;
  functions : func list;
  objects : Core_ir.constant_object list;
  flat_refs : flat_ref list;
}
