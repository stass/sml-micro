(** Lower: lowering of first-order code, the second part of the lowering
    stage.  It turns each function instance that monomorphization settled
    (Mono) into a function of the core IR, from the typed tree of the
    instance's binding at that instance, and makes the core program: tuples
    and records spread into leaves, every decision a match over leaves, every
    function closed, each recording the variables of enclosing functions it
    takes for the verdict on the limits of a call (Call_limits).  A call
    through a function value whose type is over those limits it compiles as
    the [Unreachable] fault: Call_limits refuses every closure of that type
    at its declaration, so the call never runs.

    It asks Mono only for the settled instances and the evaluator's
    values ([Mono.values]), so it makes no instance and
    meets no type over the bounds Mono counts.  It builds nothing the program
    did not write: the only [Construct] is a constructor the source
    applies, a cell of a list expression it writes, or the [SOME] of a
    conversion that returns an [option].  A top-level value
    enters as the constants of the value the evaluator computed for it.

    Its result is not validated: Core_check is the only way to a validated
    program, and a program it refuses is a compiler error. *)

(** The constants all uses of top-level values in a program may unfold
    into, together. *)
val max_constant_nodes : int

type reason =
  | Constant_too_large
      (** a use of a top-level value after which the constants of all
          such uses, their shared parts unfolded, number more than
          [max_constant_nodes] (tracker
          [lowering_value_constants_stopgap]) *)
  | Scoped_operation of Device_kind.call
      (** an operation of a device whose driver lends memory to a callback *)
  | Device_watch
  | Kind_not_handed of Device_kind.call
      (** an operation of a kind that no class of the app has a device of *)
  | Ref_pattern
      (** a [ref] pattern, which the core program does not express yet *)
  | Function_constant
      (** a use of a top-level value that holds a function value, which
          the core program has no constant for yet *)
  | Placement_without_object of { constructor : string; datatype : string }
      (** [at] on [constructor], whose values at the datatype instance
          [datatype] are an image singleton or fill slots, so it builds no
          object to place *)

(** A refusal at the construct [span] covers, the use.  What Mono
    refuses never reaches lowering. *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** What a program that runs as processes names: its messages with their
    descriptors, and the classes that have a service, in the order of the
    services' numbers. *)
type processes = { messages : App_messages.t option; services : string list; needs : string list }

(** [program ~processes authority expansion mono] is the core program of the
    instances [mono] settled, every region, placement and passed region in
    it made with [authority], the program's, which only lowering holds;
    the datatype instances as [Mono.datatypes] declares them, the
    functions in the order of [Mono.functions], each followed by the
    functions of its [while] loops and the codes of its [fn]s, in the
    order lowered, and the entries of [Mono.entries],
    its variables named from [Mono.supply].  A top-level value a function uses is read from
    [Mono.values], the evaluator's values of the same program.  The
    calls of the functions [expansion] names are expanded
    (Combinator_expansion) before the known closures are found
    (Known_closures).  Without [processes], a program with a message operation
    or a service stops as an internal error. *)
val program :
  ?processes:processes ->
  Core_name.authority ->
  Combinator_expansion.t -> Mono.t -> (Core_ir.program, error) result
