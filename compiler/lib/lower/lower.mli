(** Lower: lowering of first-order code (design 8, "Lowering"), the second
    part of design 8 step 3.  It turns each function instance that
    monomorphization settled (Mono) into a function of the core IR, from
    the typed tree of the instance's binding at that instance, and makes
    the core program of design 5: tuples and records spread into leaves,
    every decision a match over leaves, every function closed.

    It asks Mono only for the settled instances and the evaluator's
    values ([Mono.values]), so it makes no instance and
    meets no type over design 5's bounds.  It builds nothing the program
    did not write: the only [Construct] is a constructor the source
    applies, a cell of a list expression it writes, or the [SOME] of a
    conversion that returns an [option] (design 8, "Lowering").  A top-level value
    enters as the constants of the value the evaluator computed for it.

    Its result is not validated: Core_check is the only way to a validated
    program, and a program it refuses is a compiler error. *)

(** The argument words a call passes at most (design 9, "Call and
    return"). *)
val max_argument_words : int

(** The result words a call returns at most (design 9). *)
val max_result_words : int

(** The constants all uses of top-level values in a program may unfold
    into, together. *)
val max_constant_nodes : int

type reason =
  | Too_many_argument_words of {
      name : string;  (** the function, as the program names it *)
      own_words : int;  (** the words of its own arguments *)
      captured : (string * int) list;
          (** each variable of an enclosing function it uses, with its
              words, in the order of their binders; none of no words *)
    }
      (** design 5 and 9: a function's arguments, its own and the
          variables of enclosing functions it takes, are more than
          [max_argument_words] words of layout (design 6).  A [while]
          loop function is never refused: step 4 builds it as blocks of
          its caller (design 8, "SSA and slots"). *)
  | Too_many_result_words of { name : string; words : int }
      (** design 9: a function's results are more than [max_result_words]
          words of layout *)
  | Hidden_value
      (** a use of a value declared in the hidden part of a top-level
          [local], which the evaluator does not list (tracker
          [eval_hidden_local_values]) *)
  | Constant_too_large
      (** a use of a top-level value after which the constants of all
          such uses, their shared parts unfolded, number more than
          [max_constant_nodes] (tracker
          [lowering_value_constants_stopgap]) *)

(** A refusal at the construct [span] covers: the declaration of the
    function or the use.  What Mono refuses, a function value among
    them, never reaches lowering: a call that answers a function value,
    applied again, has a callee whose body Mono refused. *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [program mono] is the core program of the instances [mono]
    settled, the datatype instances as [Mono.datatypes] declares them and
    the functions in the order of [Mono.functions], each followed by the
    loop functions of its [while] loops, its variables named from
    [Mono.supply].  A top-level value a function uses is read from
    [Mono.values], the evaluator's values of the same program. *)
val program : Mono.t -> (Core_ir.program, error) result
