(** Primitive: the one closed set of what the compiler itself computes
    (design 8, "Primitives"): the overloaded operations typing
    resolves (Overload), and the named primitives the Basis binds to its
    public names ([val toInt = Primitive.u8ToI32]).

    Each fact about a primitive is a total function over this type in the
    stage that owns the fact, so a new primitive does not compile until
    every stage states it: typing its name (here) and its type
    (Initial.primitive_scheme for a named one, Infer for an overload); the
    evaluator its value and whether build-time evaluation may run it
    (Eval); lowering its instructions or its refusal (Lower).

    A named primitive is visible only where the Basis is elaborated, as
    the members of the structure [Primitive] (Initial.basis_environment);
    a program that names it gets the unbound-name diagnostic. *)

(** [andb], [orb], [xorb]: on the two's-complement pattern of the type. *)
type bitwise = And | Or | Xor

(** The shifts of design 4, "Numbers": total, so a count at or past the
    width gives 0, or the sign fill for [Right_arithmetic]. *)
type shift = Left | Right_logical | Right_arithmetic

(** What a conversion gives when the value does not fit the target type:
    design 4's naming rule, [fromInt] faults, [toU16] returns [option] and
    [truncate] keeps the low bits of the pattern, read with the target's
    signedness. *)
type misfit = Fault_overflow | None_option | Keep_low_bits

type named =
  | Quotient of Types.integer
      (** [quot]: truncates toward zero; faults [DivideByZero], and
          [Overflow] for the signed minimum by [~1] *)
  | Remainder of Types.integer
      (** [rem]: the remainder that goes with [quot], the sign of the
          dividend *)
  | Bitwise of { operation : bitwise; at : Types.integer }
  | Complement of Types.integer  (** [notb]: every bit of the pattern *)
  | Shift of { shift : shift; at : Types.integer }
      (** the value of type [at] shifted by a [word] count *)
  | Convert of { from : Types.integer; into : Types.integer; misfit : misfit }
      (** the same number at another integer type *)
  | Char_to_u8  (** a character's ordinal; no instruction *)
  | U8_to_char  (** the character of an ordinal; no instruction *)
  | Bounds_fault
      (** [unit -> 'a]: stops the process with the [Bounds] fault, for
          the Basis code SML raises [Subscript] or [Size] in *)

type t = Overloaded of Overload.t | Named of named

(** Every named primitive, in a fixed order: the members of the structure
    [Primitive].  A [Convert] from a type to itself is not one, and one
    that keeps the low bits is from [i64] or [u64] only, into a narrower
    type of the same signedness: design 4's [truncate]. *)
val all : named list

(** [name primitive] is its member name in the structure [Primitive]:
    [quotI32], [andbU8], [shiftLeftU16], [i32ToU8] (faults),
    [i32ToU8Option], [u64ToU8Truncate], [charToU8], [u8ToChar],
    [boundsFault]. *)
val name : named -> string

(** [spelling primitive] is how a diagnostic names it: an overload as a
    program writes it, a named one as [Primitive.name]. *)
val spelling : t -> string
