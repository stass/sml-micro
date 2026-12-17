(** Primitive_lowering: lowering's fact about each primitive (design 8,
    "Primitives"): the computations of the core IR it becomes, each at
    the operand type typing decided (Primitive.t), so Lower never reads an
    operation's type from its operand.  [form] is a total function
    over the closed set, so a primitive added to Primitive.t does not
    compile until its form is stated here (the negative compile test in
    compiler/test/negative_fact).  It is a module of its own, apart from
    Lower, for that test: it reads nothing but the set and the core IR's
    vocabulary, none of which depends on Primitive, so the test can
    compile it alone against the set with one member more.  Lower builds
    each form; the comments below name what it builds. *)

type form =
  | Operation of { operation : Infix.operation; at : Core_type.leaf }
      (** one operation on the pair of integers or characters [at] *)
  | Unit_equality of Infix.equality
      (** [=] or [<>] on [unit]: the constant answer, after the operands
          ran, since [unit] has one value *)
  | Constructor_equality of Infix.equality
      (** [=] or [<>] on [bool] or a nullary enum: one equality on the
          pair at the operand's leaf, an enumerated leaf that names the
          instance (a datatype's at its arguments, or [bool]), a fact of
          lowering, not of typing *)
  | Integer_operation of {
      operation : Core_ir.integer_operation;
      at : Types.integer;
    }  (** one integer operation on the pair, at [at] *)
  | Negate of Types.integer
      (** at its integer type, [0 - x], which faults where [~x] does; a
          float's sign operation is a [Float_primitive] (design 8,
          "Lowering") *)
  | Absolute of Types.integer
      (** at its integer type, a match on [x < 0] whose [true] rule
          computes [0 - x] *)
  | Complement of Types.integer
      (** [xorb] with the constant whose every bit is set *)
  | Convert of {
      from : Core_type.leaf;
      into : Core_type.leaf;
      misfit : Core_ir.misfit;
    }
      (** one conversion, faulting or keeping the low bits where the
          value does not fit *)
  | Convert_option of { from : Types.integer; into : Types.integer }
      (** to the [option] of [into]: the bounds of it that [from] can
          pass, tested; [SOME] of the conversion when every test passes,
          [NONE] otherwise *)
  | Fault of Core_ir.fault  (** the fault, after its [unit] operand *)
  | Float_primitive
      (** a primitive whose operand or result is a float: never built,
          since Mono refuses every float value first (floats are not
          compiled yet) *)

val form : Primitive.t -> form
