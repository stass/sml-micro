(** Core_check: the one checker of the core IR's invariants, which is the
    validation of the core program that the locality check reads.  Its
    verdict is the only way to a
    validated program ([t]).  A failure is a compiler error, never a
    diagnostic about the source program: it names the invariant the
    program breaks and where. *)

(** The invariants, each named by what it keeps true. *)
type invariant =
  | One_definition
      (** every variable, function, region and datatype instance is
          defined once *)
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
  | Whole_build
      (** a build's fields make a whole value: each of 1 to 64 bits, held
          by the words of its integer, and together no more than a byte or
          bit string holds, whole bytes for [bytes]; and a write to an
          open build is no wider than a field may be *)
  | Scoped_interface
      (** the callback of a scoped call takes what its operation lends, each
          parameter that borrows marked [local], marks no result [local], and
          takes no region: so it keeps nothing of what is lent *)
  | Exact_leaves
      (** a call, a constructor, a constant, a match, a jump, a case's
          fields and a block give and take exactly as many leaves as their
          place takes, and a match has a rule to give them; a function
          captures no more leaves than it takes parameters; a [Fn] gives
          exactly its code's captured leaves (exact captures); a call's
          contract has a mark for each of its arguments and results, of a
          callee that captures nothing *)
  | Constant_range
      (** every constant is a value of its type, and a region's limit a
          count of bytes below [2^32] *)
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
  | One_entry
      (** every function is entered in one way, by its [role]: no plain
          call and no entry names closure code *)
  | Region_scope
      (** a region an allocation places in or a call passes is open where
          it is named: the region parameter of the same function or a
          [Region_block] around the place *)
  | Innermost_region
      (** that region is the innermost open there, the nearest enclosing
          [Region_block] or, where none is open, the region parameter *)
  | Region_passing
      (** a call passes a region exactly when its callee takes one: a
          direct call's function, or the function type it calls through;
          an entry, which no call enters, takes none *)

type failure = { invariant : invariant; span : Span.t; what : string }

(** How a function is entered, one way for each function. *)
type role =
  | Direct
      (** by a plain call, which passes all its parameter leaves, its own
          and then its captured ones; an entry is direct code *)
  | Closure
      (** only with a closure of itself: by a call through a function
          value, or by a direct call whose environment is a closure of it,
          so its captured parameters always come from that closure *)


(** A program the checker accepted. *)
type t

(** [check program] is [program] validated, or the first invariant it
    breaks, in the order of its declarations and of evaluation. *)
val check : Core_ir.program -> (t, failure) result

val program : t -> Core_ir.program

(** [checks_run ()]: how many programs [check] has judged in this process,
    accepted or not; the counting tests read how many validations one
    build takes from it. *)
val checks_run : unit -> int

(** [known_closure validated operand] is [Some c] when [operand], a value
    of the validated program, is a closure of code [c] on every path by the
    rule [Known_closure] ([closure_code]), read from the identities the
    checker accepted: a variable a [Fn] of [c] defines, a captured
    parameter whose capture is known to hold a closure of [c], or a
    constant closure of [c]; [None] otherwise. *)
val known_closure : t -> Core_ir.operand -> Core_name.func option

(** [role validated func] is the role of [func], a function of the
    validated program: closure code where some reference names it in a
    closure role, as the code of a [Fn], as the code a capture is known to
    hold a closure of, or as the callee of a call with an environment, and
    direct code otherwise.  The checker derives it once, refuses a plain
    call or an entry of closure code by it ([One_entry]), and every later
    reader of the program takes it from here. *)
val role : t -> Core_name.func -> role

(** [closure_type validated func] is the type of a closure of [func], a
    function of the validated program: its own parameters to its results,
    passing a region where [func] takes one.  The checker holds every
    [Fn] of closure code and every closure object to it, so a call through
    a function value can enter only closure code whose closure type equals
    the value's type ([Core_type.equal]). *)
val closure_type : t -> Core_ir.func -> Core_type.leaf

(** What a closure of known code is: the one statement of the rule
    [Known_closure] judges by, which Known_closures derives the known
    captures with. *)

(** [split_by_capture func values]: [values], whose last ones stand for
    [func]'s captured parameters (its parameters, a plain call's
    arguments, or a [Fn]'s captures, which are only those), cut into the
    ones for its own parameters and, for each of its captures in order,
    the [leaves] ones that capture arrives in.  [None] where [values] are
    fewer than its captures' leaves. *)
val split_by_capture :
  Core_ir.func -> 'a list -> ('a list * 'a list list) option

(** [closures_defined binding]: each variable [binding] defines that is a
    closure of one code on every path, with that code: every variable a
    [Fn] defines, of the [Fn]'s code; none for any other computation. *)
val closures_defined : Core_ir.binding -> (Core_name.var * Core_name.func) list

(** [closure_code ~known ~closure_object operand]: the code [operand] is a
    closure of on every path, where [known] gives that code for each
    variable it is known for: one of [closures_defined], or a captured
    parameter whose capture is known to hold a closure; and
    [closure_object] gives it for each constant object, by number, that is
    a [Closure].  Any other constant, a join's parameter or a call's
    result never is one. *)
val closure_code :
  known:(Core_name.var -> Core_name.func option) ->
  closure_object:(int -> Core_name.func option) ->
  Core_ir.operand ->
  Core_name.func option

(** [invariant_name invariant] is the invariant's name in messages:
    ["one definition"], ["scope"] and so on. *)
val invariant_name : invariant -> string

(** [operand_and_result_types datatypes computation]: for an operation,
    an integer operation, a conversion, a window load, a byte reversal or
    a field's check, the types of its operands and
    the types of the leaves it defines, or what is wrong where it is not
    defined at its types; [None] for any other computation.  It is the
    one statement of these facts, which this checker and the SSA checker
    (Ssa_check) both judge by; [datatypes] are the program's
    declarations, which say whether a datatype is an enumeration. *)
val operand_and_result_types :
  Core_ir.datatype_declaration list ->
  Core_ir.computation ->
  (Core_type.leaf list * Core_type.leaf list, string) result option

(** [put_fault ~type_of ~value ~width]: what keeps the low [width] bits of
    [value] from being written to an open build, which takes what a field of
    a build takes and a character's byte. *)
val put_fault :
  type_of:(Core_ir.operand -> Core_type.leaf) ->
  value:Core_ir.operand ->
  width:int ->
  string option

(** [build_fault ~type_of build]: what keeps [build], whose operands are of
    the types [type_of] gives, from making a whole value, if anything the
    build alone shows: the one statement of a build's shape
    ([Whole_build]), which this checker and Ssa_check both judge by. *)
val build_fault : type_of:(Core_ir.operand -> Core_type.leaf) -> Core_ir.build -> string option

(** [held_leaf ref leaf]: the type of the leaf at [leaf] of what a ref of
    type [ref] holds, or what is wrong where [ref] is not a ref holding
    that leaf.  The one statement of a ref operation's types, which this
    checker and Ssa_check both judge by. *)
val held_leaf : Core_type.leaf -> int -> (Core_type.leaf, string) result

(** Whether a signed byte holds the number, as the constant that a step adds
    to an index is held. *)
val signed_byte : int -> bool

(** The type of an array's index and length, and of a vector's: [int]. *)
val index_type : Core_type.leaf

(** [is_array_option declaration array]: [declaration] has option's
    shape around [array], one constructor with no payload and one whose
    payload is [array] alone: the result a checked new array defines, whose
    null is the constructor without a payload. *)
val is_array_option : Core_ir.datatype_declaration -> Core_type.leaf -> bool

(** What a message step defines: these leaves; or one datatype of option's
    shape, a constructor of no argument and then one of [payload], and the leaves
    [after] it. *)
type defined =
  | Leaves of Core_type.leaf list
  | Option_then of { payload : Core_type.leaf list; after : Core_type.leaf list }

(** [defines declaration defined leaves]: whether [leaves] are what [defined]
    states. *)
val defines :
  (Core_type.datatype -> Core_ir.datatype_declaration) -> defined -> Core_type.leaf list -> bool

(** The types of the operands of a step on mailboxes or addresses, in the order
    of [Core_ir.message_step_operands], and what it defines.  The one statement
    of them, which this checker and Ssa_check both judge by. *)
val message_step_types : Core_ir.message_step -> Core_type.leaf list * defined

(** [element_leaves ~writable indexed]: the leaves of an element of an
    object of type [indexed], an array or, unless [writable], a vector,
    or what is wrong where it is neither.  The one statement of an element
    operation's types, which this checker and Ssa_check both judge by. *)
val element_leaves : writable:bool -> Core_type.leaf -> (Core_type.leaf list, string) result
