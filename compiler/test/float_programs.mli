(** Float_programs: the float vectors and the bit-operation vectors of
    design 9 ("Floating point", "Tests") as SMLMicro programs over the
    Basis structures [Real] and [F32], each with its expected result
    written down, never computed: the vectors of
    spec/isa/float_vectors.txt whose operation the Basis names, the
    bit-operation vectors, one value computed twice, and a use of every
    other member of [Real] and [F32], so that the build compiles each
    structure whole.  The differential test runs them (differential.ml). *)

(** What a vector gives: a float by its pattern, a truth value or an
    integer. *)
type result =
  | Pattern of Float_pattern.t
  | Truth of bool
  | Integer of Exact.t

(** A vector gives a result, or faults with [Overflow]. *)
type outcome = Gives of result | Overflows

(** One operation at one operand: [fun step PARAMETERS = BODY] applied to
    [ARGUMENT], an expression that names the Basis and nothing else, whose
    result has the type [result_ty]. *)
type vector = {
  name : string;
  parameters : string;
  body : string;
  argument : string;
  result_ty : Program_gen.ty;
  outcome : outcome;
}

(** [isa_vectors text]: the vectors of spec/isa/float_vectors.txt, whose
    contents [text] is, that the Basis names an operation for, and the
    mnemonics of those it leaves out, which spec/isa and the runtime's
    vectors run: the square root and the conversions from [u64] and to
    [i64], which the Basis does not offer yet (tracker
    float_square_root_name, float_conversion_names).  A line it cannot
    read, or a mnemonic it does not know, fails with [Failure]. *)
val isa_vectors : string -> vector list * string list

(** The bit-operation vectors of design 9 that the Basis can express, and
    more of the same kind: a sign operation keeps every bit it does not
    set, a signaling NaN's payload included. *)
val bit_operations : vector list

(** Design 9's one value computed twice: a negated NaN with a payload, a
    subnormal sum and a tie. *)
val computed_twice : vector list

(** Every member of [Real] and [F32] that the vectors above leave out,
    and the top-level conversions. *)
val basis_members : vector list

(** The members of [Real] and [F32] whose Basis code calls the top-level
    [not], a function value ([val not = Bool.not]), which the build refuses
    until closures are compiled (plan M5.4; tracker
    basis_not_function_value): the evaluator must give their results, and
    the build must refuse them. *)
val awaiting_function_values : vector list

(** A program of vectors that give results: each vector's [step] applied
    once by a top-level [val], which the build evaluates (design 8,
    "Top-level values"), and once in [main] at run time; [main] returns
    the tuple of both, vector by vector, the top-level one first, so
    [expected] repeats each result.  [names] are the vectors' names, in
    order. *)
type program = {
  program_name : string;
  names : string list;
  ty : Program_gen.ty;
  text : string;
  expected : result list;
}

(** [programs vectors]: the vectors that give results, in order, grouped
    into programs of one result type whose [main] returns no more words
    than a call returns (Call_limits.max_result_words). *)
val programs : vector list -> program list

(** [faulting vector]: for a vector that overflows, the program that
    applies it in [main], which must fault, and the one that applies it in
    a top-level [val], which the build must refuse. *)
val faulting : vector -> string * string
