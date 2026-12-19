(** Call_limits: the verdict on the limits of a call (design 8,
    "Lowering"; design 5), taken once on the validated core program of
    design 5, before any pass of design 8 step 3, so no optimization
    changes which programs are refused.  One off switch does: that core
    program holds the functions of [Option] and [Result] already
    expanded where called (Combinator_expansion), and an expanded one is
    reached by no call, so its limits are checked only under the off
    switch [Keep_calls], which can refuse a call that the expansion
    compiles, as [getOpt] at a pair of twelve words.

    A function that a call enters must take at most [max_argument_words]
    argument words, its own and those of the variables of enclosing
    functions it takes, and give at most [max_result_words] result words
    (design 9), counted in the words of layout (design 6).  A function
    with one continuation (One_continuation) is built as blocks of the
    function its calls return to, so it is no call and has no limits; one
    that never runs is never built either.  A call through a function
    value passes the parameters of the value's type and returns its
    results, whatever function it reaches, so each one in a function that
    is built is held to the same limits, even where no function of that
    type is built and the call never runs.

    The same check, first, takes the verdict on elements (design 8, "Lowering";
    design 9, "Elements wider than the bound"): every array or vector type
    the program names, in any function or payload (Leaf_uses), has an
    element of at most [Image.element_words] words, the element bound,
    counted in the words of layout. *)

(** The argument words a call passes at most: the words a call's move
    reaches ([Isa.call_words]) but one, the closure of a callee that has
    one. *)
val max_argument_words : int

(** The result words a call returns at most, as many as the argument
    words. *)
val max_result_words : int

(** [over_limits layout checked]: the functions of [checked], in its
    order, that [check] refuses for their limits.  A pass that adds calls
    after the verdict judges its output with it, and keeps a change only
    where none is, so the verdict stays the only refusal of a call's
    limits. *)
val over_limits : Layout.t -> Core_check.t -> Core_name.func list

type reason =
  | Too_many_argument_words of {
      name : string;  (** the function, as the program names it *)
      own_words : int;  (** the words of its own arguments *)
      captured : (string * int) list;
          (** each variable of an enclosing function it uses, with its
              words, in the order of their binders; none of no words *)
    }
  | Too_many_result_words of { name : string; words : int }
  | Value_call_argument_words of int
      (** a call through a function value whose type takes this many
          argument words *)
  | Value_call_result_words of int
      (** a call through a function value whose type gives this many
          result words *)
  | Element_too_wide of { collection : string; words : int }
      (** [collection], an array or a vector type as listings write it,
          has an element of [words] words *)

(** A refusal at the declaration of the function, [span], or for an
    element, at a position that names its type (Leaf_uses). *)
type error = { reason : reason; span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [check layout checked] refuses the first array or vector type of
    [checked], in the order of Leaf_uses, whose element is over the
    bound; then the first function, in its order, that is built as a
    function of its own and is over a limit, its arguments checked before
    its results; then the first call through a function value over a
    limit, at the call, in the order of the functions that are built and
    of their bindings (Core_tree.bindings).  [checked] is the core program of design 5 and [layout]
    the layout of its datatype instances. *)
val check : Layout.t -> Core_check.t -> (unit, error) result
