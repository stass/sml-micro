(** Lower: lowering of first-order code (design 8, "Lowering"), the second
    part of design 8 step 3.  It turns each function instance that
    monomorphization settled (Mono) into a function of the core IR, from
    the typed tree of the instance's binding at that instance, and makes
    the core program of design 5: tuples and records spread into leaves,
    every decision a match over leaves, every function closed.

    It asks Mono only [leaves] and [callee], so it makes no instance and
    meets no type over design 5's bounds.  It builds nothing the program
    did not write: the only [Construct] is a constructor the source
    applies, or a cell of a list expression it writes.  A top-level value
    enters as the constants of the value the evaluator computed for it.

    Its result is not validated: Core_check is the only way to a validated
    program, and a program it refuses is a compiler error. *)

(** The argument words a call passes at most (design 9, "Call and
    return"). *)
val max_argument_words : int

(** The constants one use of a top-level value may unfold into. *)
val max_constant_nodes : int

(** What a nested function or a [while] loop is, for the capture
    refusal. *)
type closed_code = Nested_function of string | While_loop

type reason =
  | Too_many_argument_words of {
      code : closed_code;
      own_words : int;  (** the words of its own arguments *)
      captured : (string * int) list;
          (** each variable of an enclosing function it uses, with its
              words, in the order of their binders *)
    }
      (** design 5: the variables of enclosing functions that nested code
          uses are parameters of it, and with its own arguments they pass
          more than [max_argument_words].  Until layout (step 4) settles
          a datatype's slots, a datatype leaf counts as the most a flat
          datatype takes (tracker [capture_words_before_layout]). *)
  | Hidden_value
      (** a use of a value declared in the hidden part of a top-level
          [local], which the evaluator does not list (tracker
          [eval_hidden_local_values]) *)
  | Primitive_not_compiled of Primitive.t
      (** an application of a primitive lowering has no instructions
          for yet (design 8, "Primitives"; tracker
          [primitive_lowering]) *)
  | Constant_too_large
      (** a use of a top-level value whose constants, its shared parts
          unfolded, number more than [max_constant_nodes] (tracker
          [lowering_value_constants_stopgap]) *)

(** A refusal at the construct [span] covers: the declaration of the
    nested function, the [while] expression or the use.  What Mono
    refuses, a function value among them, never reaches lowering: a call
    that answers a function value, applied again, has a callee whose
    body Mono refused. *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [program names mono values] is the core program of the instances
    [mono] settled, the datatype instances as [Mono.datatypes] declares
    them and the functions in the order of [Mono.functions], each
    followed by the loop functions of its [while] loops.  [names] is the
    supply [mono] was made from; [values] are the evaluator's values of
    the program's top-level binders, which every top-level value a
    function uses must be among. *)
val program :
  Core_name.supply ->
  Mono.t ->
  Eval.binding list ->
  (Core_ir.program, error) result
