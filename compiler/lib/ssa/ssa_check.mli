(** Ssa_check: the one checker of the SSA form's invariants.  Its verdict is the only way to a validated SSA
    program ([t]), which slot assignment takes.  A failure is a compiler
    error, never a diagnostic about the source program: it names the
    invariant the program breaks and where.  The types of an operation,
    an integer operation and a conversion are judged by the one statement
    the core IR's checker judges them by
    (Core_check.operand_and_result_types). *)

(** The invariants, each named by what it keeps true. *)
type invariant =
  | One_definition
      (** every value, function and datatype instance is defined once *)
  | Dominance
      (** a use is the value its definition made, and the definition
          dominates it: earlier in the use's block, or in a block that
          dominates the use's *)
  | Declared
      (** every function, datatype instance, constructor and block named
          is one the program declares, and every function has an entry *)
  | Leaf_computation
      (** an instruction is a leaf computation: an operation, an integer
          operation, a conversion, a call, a closure allocation, a
          constructor or an operation on an object *)
  | Whole_build
      (** a build's fields make a whole value: each of 1 to 64 bits, held
          by the words of its integer, and together no more than a byte or
          bit string holds, whole bytes for [bytes].  A write to an open
          build is held to the width of a field.  A whole build is one
          instruction, so nothing stands between its reserve and its seal *)
  | Open_build
      (** a build that a body writes in steps is open from its reserve to its
          seal, on every path: a copy, a write and a seal stand only where
          a build is open, a reserve only where none is, and a seal names
          the placement its reserve opened it at.  While it is open the function
          runs field loads, copies and writes alone and does not end, so
          nothing allocates, collects, opens or leaves a region, calls, or
          faults but a copy or a write.  A loop of either is therefore
          blocks of the function that holds the reserve and the seal *)
  | Exact_edges
      (** every edge passes exactly its target's parameters, each at its
          type: a jump its arguments, a constructor case the payload
          leaves it reads, a value case and a default nothing *)
  | Exact_leaves
      (** a call, a constructor, a constant, a return and a tail call give
          and take exactly as many leaves as their place takes, and a tail
          call's callee returns exactly its caller's result types *)
  | One_entry
      (** every function is entered only as its role allows: a call that
          names its callee passes a closure exactly where the callee is
          closure code ([Ssa_ir.Closure]), and no edge enters the entry
          block of closure code, which reads its captures from its closure
          on entry and so is entered only by a call.  The closure passed is
          checked by its type alone, not as a closure of the callee *)
  | Contents
      (** a closure allocation ([Fn]) or a constant closure names closure
          code whose captures are those its function had in the core
          program the locality verdict read ([captures]), in number and
          type, and an allocation gives one operand for each, at its
          type, as a constructor gives its payload; so no pass adds,
          drops or retypes a capture, in a closure or in the code that
          reads it, and none builds a closure of code the verdict did not
          read *)
  | Operand_type
      (** every operand, subject, case and defined leaf is at the leaf
          type its place takes *)
  | Operation_type  (** every operation is at a type it is defined at *)
  | Constant_range  (** every constant is a value of its type *)
  | Total_switch
      (** a switch's cases are distinct, and it has a default unless they
          name every value of a [bool] or a datatype instance *)
  | Reachable  (** every block is reachable from the entry *)
  | Region_stack
      (** every point of a function has a stack of open regions, by name:
          the function's region parameter, where it takes one, at the
          bottom; an entry pushes its region and a leave pops it.  A
          function enters each region at one instruction, never its own
          region parameter, so a name stands for one opening.  Every
          edge into a block arrives with the same stack; a leave, an
          allocation placed in a region and a call passing one name the
          top; a call passes a region exactly where its callee takes one,
          a tail call passing the function's own; a value that can hold a
          reference, defined while a region was open, is not used once
          that region is left: a leave reads its block's parameters while
          its region is open and defines their new names once it is left,
          as every instruction defines its values where it has run (that
          what the exits pass references no object of the region left is
          the locality verdict's, not checked here); and a return or
          a tail call stands where every region the function entered is
          left, so the caller's innermost region is its own again *)
  | Exits
      (** a leave is the first instruction of its block, which only
          exits ([Ssa_ir.Exit]) enter, and an exit enters only such a
          block: what a region gives is what its exits pass, which only
          SSA building makes and no pass changes *)
  | Built
      (** a field load names a constructor known to have built its
          subject: the only one of its datatype, or the one a constructor
          case tested whose edge alone enters a block that dominates the
          load.  So the load finds the shape it names and cannot fault *)

type failure = { invariant : invariant; span : Span.t; what : string }

(** The captures of each function of a validated core program, as the
    types of its captured parameter leaves in order: what the locality
    verdict read of every closure.  The passes between the verdict and
    this checker take the program through other core programs, which
    could change a function's captures and its closures alike; the
    lists the checker holds closures to come from the verdict's program,
    not from the one it checks.  The lists of a core program are read
    only from the verdict's token, which no other core program can stand
    in for. *)
type captures

(** [captures accepted]: the captures of each function that is closure
    code in the core program the locality verdict [accepted]; direct code
    has none here, so a closure of it is refused. *)
val captures : Locality_check.accepted -> captures

(** No function's captures: the lists of a program that builds no
    closure.  A closure checked against them is refused. *)
val no_captures : captures

(** A program the checker accepted. *)
type t

(** [check captures program] is [program] validated, its closures held to
    [captures], or the first invariant it breaks, in the order of its
    declarations, its functions and, in each, of reachability, then of
    its blocks from the entry down the dominator tree. *)
val check : captures -> Ssa_ir.program -> (t, failure) result

val program : t -> Ssa_ir.program

(** [closure_type func] is the type of a closure of [func], closure code of a
    program the checker accepted.  A value of a function type is a closure of
    code whose closure type equals it. *)
val closure_type : Ssa_ir.func -> Core_type.leaf

(** [captures_held checked]: the captures [checked]'s closures were held
    to, for checking a program a pass makes of it. *)
val captures_held : t -> captures

(** [invariant_name invariant] is the invariant's name in messages:
    ["one definition"], ["dominance"] and so on. *)
val invariant_name : invariant -> string
