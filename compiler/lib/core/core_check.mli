(** Core_check: the one checker of the core IR's invariants (design 8,
    "Core IR"), which is the validation of the core program of design 5,
    "What the rules are checked on".  Its verdict is the only way to a
    validated program ([t]).  A failure is a compiler error, never a
    diagnostic about the source program: it names the invariant the
    program breaks and where. *)

(** The invariants, each named by what it keeps true. *)
type invariant =
  | One_definition
      (** every variable, function and datatype instance is defined once *)
  | Scope
      (** a use is the variable its definition made, after the definition,
          in the same function and inside the block the definition lies
          in *)
  | Declared
      (** every function, datatype instance and constructor named, an
          entry among them, is one the program declares, the very value declared, and every jump
          names a join point of its decision *)
  | Operand_type
      (** every operand, pattern, block result and defined leaf is at the
          leaf type its place takes *)
  | Operation_type  (** every operation is at a type it is defined at *)
  | Exact_leaves
      (** a call, a constructor, a constant, a match, a jump, a case's
          fields and a block give and take exactly as many leaves as their
          place takes, and a match has a rule to give them; a function
          captures no more leaves than it takes parameters; a [Fn] gives
          exactly its code's captured leaves (exact captures) *)
  | Constant_range  (** every constant is a value of its type *)
  | Total_switch
      (** a switch's cases are distinct, and it has a default unless they
          name every value of a [bool] or a datatype instance *)
  | Known_closure
      (** the environment of a direct call is a closure of the callee on
          every path: a variable a [Fn] of the callee defines, or a
          captured parameter whose capture is known to hold one; and every
          value such a captured parameter receives, from a direct call
          without an environment or from a [Fn], is one, so a copy, a
          join or a call's result never stands for it; an entry, whose
          arguments come from outside, has no known capture *)

type failure = { invariant : invariant; span : Span.t; what : string }

(** A program the checker accepted. *)
type t

(** [check program] is [program] validated, or the first invariant it
    breaks, in the order of its declarations and of evaluation. *)
val check : Core_ir.program -> (t, failure) result

val program : t -> Core_ir.program

(** [invariant_name invariant] is the invariant's name in messages:
    ["one definition"], ["scope"] and so on. *)
val invariant_name : invariant -> string

(** [operand_and_result_types datatypes computation]: for an operation,
    an integer operation or a conversion, the types of its operands and
    the type of the leaf it defines, or what is wrong where it is not
    defined at its types; [None] for any other computation.  It is the
    one statement of these facts, which this checker and the SSA checker
    (Ssa_check) both judge by; [datatypes] are the program's
    declarations, which say whether a datatype is an enumeration. *)
val operand_and_result_types :
  Core_ir.datatype_declaration list ->
  Core_ir.computation ->
  (Core_type.leaf list * Core_type.leaf, string) result option

(** [held_leaf ref leaf]: the type of the leaf at [leaf] of what a ref of
    type [ref] holds, or what is wrong where [ref] is not a ref holding
    that leaf.  The one statement of a ref operation's types, which this
    checker and Ssa_check both judge by. *)
val held_leaf : Core_type.leaf -> int -> (Core_type.leaf, string) result

(** The type of an array's index and length, and of a vector's: [int]. *)
val index_type : Core_type.leaf

(** [element_leaves ~writable indexed]: the leaves of an element of an
    object of type [indexed], an array or, unless [writable], a vector,
    or what is wrong where it is neither.  The one statement of an element
    operation's types, which this checker and Ssa_check both judge by. *)
val element_leaves : writable:bool -> Core_type.leaf -> (Core_type.leaf list, string) result
