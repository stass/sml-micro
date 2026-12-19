(** Lower: lowering of first-order code (design 8, "Lowering"), the second
    part of design 8 step 3.  It turns each function instance that
    monomorphization settled (Mono) into a function of the core IR, from
    the typed tree of the instance's binding at that instance, and makes
    the core program of design 5: tuples and records spread into leaves,
    every decision a match over leaves, every function closed, each
    recording the variables of enclosing functions it takes for the
    verdict on the limits of a call (Call_limits).

    It asks Mono only for the settled instances and the evaluator's
    values ([Mono.values]), so it makes no instance and
    meets no type over design 5's bounds.  It builds nothing the program
    did not write: the only [Construct] is a constructor the source
    applies, a cell of a list expression it writes, or the [SOME] of a
    conversion that returns an [option] (design 8, "Lowering").  A top-level value
    enters as the constants of the value the evaluator computed for it.

    Its result is not validated: Core_check is the only way to a validated
    program, and a program it refuses is a compiler error. *)

(** The constants all uses of top-level values in a program may unfold
    into, together. *)
val max_constant_nodes : int

type reason =
  | Hidden_value
      (** a use of a value declared in the hidden part of a top-level
          [local], which the evaluator does not list (tracker
          [eval_hidden_local_values]) *)
  | Constant_too_large
      (** a use of a top-level value after which the constants of all
          such uses, their shared parts unfolded, number more than
          [max_constant_nodes] (tracker
          [lowering_value_constants_stopgap]) *)
  | Ref_pattern
      (** a [ref] pattern, which the core program does not express yet *)
  | Object_constant
      (** a use of a top-level value that holds a ref, an array or a
          vector, which the core program has no constant for yet *)
  | Function_constant
      (** a use of a top-level value that holds a function value, which
          the core program has no constant for yet *)

(** A refusal at the construct [span] covers, the use.  What Mono
    refuses, a function used as a value among them, never reaches
    lowering. *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [program mono] is the core program of the instances [mono]
    settled, the datatype instances as [Mono.datatypes] declares them, the
    functions in the order of [Mono.functions], each followed by the
    functions of its [while] loops and the codes of its [fn]s, in the
    order lowered, and the entries of [Mono.entries],
    its variables named from [Mono.supply].  A top-level value a function uses is read from
    [Mono.values], the evaluator's values of the same program. *)
val program : Mono.t -> (Core_ir.program, error) result
