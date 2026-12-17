(** Call_limits: the verdict on the limits of a call (design 8,
    "Lowering"; design 5), taken once on the validated core program of
    design 5, before any pass of design 8 step 3, so no optimization and
    no off switch changes which programs are refused.

    A function that a call enters must take at most [max_argument_words]
    argument words, its own and those of the variables of enclosing
    functions it takes, and give at most [max_result_words] result words
    (design 9), counted in the words of layout (design 6).  A function
    with one continuation (One_continuation) is built as blocks of the
    function its calls return to, so it is no call and has no limits; one
    that never runs is never built either. *)

(** The argument words a call passes at most (design 9, "Call and
    return"). *)
val max_argument_words : int

(** The result words a call returns at most (design 9). *)
val max_result_words : int

type reason =
  | Too_many_argument_words of {
      name : string;  (** the function, as the program names it *)
      own_words : int;  (** the words of its own arguments *)
      captured : (string * int) list;
          (** each variable of an enclosing function it uses, with its
              words, in the order of their binders; none of no words *)
    }
  | Too_many_result_words of { name : string; words : int }

(** A refusal at the declaration of the function, [span]. *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [check layout checked] refuses the first function of [checked], in
    its order, that is built as a function of its own and is over a
    limit, its arguments checked before its results; [checked] is the core program of design 5 and
    [layout] the layout of its datatype instances. *)
val check : Layout.t -> Core_check.t -> (unit, error) result
