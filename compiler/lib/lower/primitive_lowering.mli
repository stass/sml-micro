(** Primitive_lowering: lowering's fact about each primitive (design 8,
    "Primitives"): the computations of the core IR it becomes, which
    Lower builds at the leaf types of the use.  [form] is a total function
    over the closed set, so a primitive added to Primitive.t does not
    compile until its form is stated here (the negative compile test in
    compiler/test/negative_fact).  It is a module of its own, apart from
    Lower, for that test: it reads nothing but the set and the core IR's
    vocabulary, none of which depends on Primitive, so the test can
    compile it alone against the set with one member more.  Lower builds
    each form; the comments below name what it builds. *)

type form =
  | Operation of Infix.operation  (** one operation on the pair *)
  | Integer_operation of Core_ir.integer_operation
      (** one integer operation on the pair, at the type of its result *)
  | Negate of Types.integer
      (** at its integer type, [0 - x], which faults where [~x] does; a
          float's sign operation is a [Float_primitive] (design 8,
          "Lowering") *)
  | Absolute of Types.integer
      (** at its integer type, a match on [x < 0] whose [true] rule
          computes [0 - x] *)
  | Complement  (** [xorb] with the constant whose every bit is set *)
  | Convert of Core_ir.misfit
      (** one conversion to the type of its result, faulting or keeping
          the low bits where the value does not fit *)
  | Convert_option of Types.integer
      (** to the [option] of this type: the bounds of it that the
          operand's type can pass, tested; [SOME] of the conversion when
          every test passes, [NONE] otherwise *)
  | Fault of Core_ir.fault  (** the fault, after its [unit] operand *)
  | Float_primitive
      (** a primitive whose operand or result is a float: never built,
          since Mono refuses every float value first (floats are not
          compiled yet) *)

val form : Primitive.t -> form
