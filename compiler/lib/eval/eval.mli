(** Eval: the reference evaluator, the oracle the compiled program is tested
    against.  It runs the typed tree of a program that typing and the match
    check have accepted, by SMLMicro's dynamic rules: call by value, operands
    and fields left to right, a match subject evaluated once and its first
    matching rule taken, and integers exact with the width of their type
    applied to every result (Integer_arithmetic).

    Its work is bounded by steps: each expression evaluated, each pattern node
    matched and each declaration counts one, and an operation whose work grows
    with a size in the program counts one for each element it processes (each
    charge in eval.ml names what it counts).  A step does at most a fixed
    amount of work and allocation, up to the logarithm of the scope's size, so
    the bound limits the build's time and memory.  The count is a function of
    the program alone.

    What build-time evaluation may not run it refuses by name ([Unsupported])
    when evaluation reaches it, and never answers instead.  A branch not taken
    refuses nothing.

    Regions run only when the program runs (the entry): each entry of a
    region block is a region of its own, and [e at r] places the object [e]
    builds in [r].  The evaluator runs without resource limits, so a
    region's limit bounds nothing and no [RegionLimit] is raised.  Every
    value carries the youngest region it reaches (Value).  What a device lends
    to a callback lies in a region of that call, which ends as the callback
    returns.  The result of a block, or of such a callback, that reaches the
    scope's own region stops the run with [Region_ended],
    and a value that reaches a region, stored into a ref, an
    array slot or a vector element stops it with [Region_stored].  Those
    are the only ways a value can outlive its region, so no other use is
    checked.  On the paths a run takes, the store check is evidence that a
    mutable field or a vector element holds only the heap and the image,
    judged by what a value reaches, not where the program got it.

    Its own nesting is bounded: [max_depth] evaluations may be open at
    once, so a deep recursion in the program stops with [Too_deep] instead
    of exhausting the host stack.  An expression in tail position, as SML
    has it (the body of a function, of [let] and of a [case] rule, a branch
    of [if], the right operand of [andalso] and [orelse], the last
    expression of a sequence), opens no new evaluation, so a loop written
    as tail recursion runs in constant depth however long it runs. *)

(** How many evaluations may be open at once. *)
val max_depth : int

(** The steps the evaluation of a program's top-level values may take,
    all of them together, the Basis's included. *)
val step_bound : int

type unsupported = Eval_types.unsupported

type stop = Eval_types.stop

type stopped = Eval_types.stopped

type binding = Eval_types.binding

type outcome = Eval_types.outcome

type process = Eval_types.process

(** [program typed] evaluates the top-level declarations of [typed] in
    source order, each seeing the values of those before it, and stops at
    the first stop.  The Basis is code of the program like any other: its
    declarations come first, and the bindings answered include its.  The
    steps of all declarations together may not exceed [step_bound]; a
    test gives a smaller bound to reach it in few steps.

    [entry] is a top-level binder, which the caller resolves through the
    program's environment.  When no declaration stops, its value is
    applied to [()] as the program does when it runs, or to [writer],
    lent as a local value for as long as it runs, on a budget of its
    own of [step_bound] steps: what only build-time evaluation refuses
    runs there, refs included.  [Invalid_argument] when [entry] is not a
    binder of the top level of [typed]. *)
val program :
  ?step_bound:int ->
  ?entry:Value_var.t ->
  ?writer:Writer.t ->
  Typed_tree.program ->
  outcome

(** A process that starts at [entry], a top-level binder: at [address], with a
    mailbox of messages of the type [messages], or with none where its entry
    takes a unit alone. *)
type start = {
  app : int;  (** the number of its app, 0 to 65,535 *)
  codec : Message_codec.t;
  entry : Value_var.t;
  address : Value.address;
  devices : int option;  (** how many its process holds; none for a unit *)
  messages : Types.t option;
}

(** [process outcome ~step_bound start] is the process of [start] in the
    program whose top level [outcome] is the evaluation of, which did not stop,
    evaluated up to the first thing it does.  All it evaluates until its end
    takes at most [step_bound] steps.  It holds nothing mutable that another
    process holds: a top-level value has no ref and no array, and a message
    reaches it as bytes. *)
val process : outcome -> step_bound:int -> start -> process

(** The constructor of [sendError] for a refusal; the span is of an internal error
    where there is none. *)
val send_error_constructor : Span.t -> Eval_types.refusal -> Constructor.t

(** The constructor of [replyError] for a refusal, which is not [Full]. *)
val reply_error_constructor : Span.t -> Eval_types.refusal -> Constructor.t

(** The constructor of [buildError] for a refusal, likewise. *)
val build_error_constructor : Span.t -> Writer.refusal -> Constructor.t

(** The constructor of [sendError] that a program sees a refusal as. *)
val refusal_name : Eval_types.refusal -> string

(** [describe_stop stopped] is one line that says why and where evaluation
    stopped: printable ASCII, without a newline. *)
val describe_stop : stopped -> string
