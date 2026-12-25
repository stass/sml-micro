(** Effect_summary: what each function of the core program the locality
    rules accepted may do, and the effect annotations held to it.

    That program, lowering's output before any optimization, is where the
    summaries are taken because every function lowering made is a
    function there, a function construction later builds into its
    caller's blocks included, and no later pass adds an allocation or a
    call of other code or moves an allocation between the heap and a
    region; later passes only remove them or make a call more exact.  So
    a summary holds for the emitted code and a violation names the
    functions the source declares; and since the summaries are taken
    before any optimization, no optimization or off switch of one changes
    a verdict.

    An effect is a kind of operation a function may run, in its own body,
    its nested blocks included, or in a function it may call, directly or
    through a chain of calls.  The summary is conservative: every call a
    function may make counts, whether or not it runs.  Which function values
    a function calls, and what each can be, is Function_values' answer.  So a
    function that calls its parameter gives the effect of an argument to the
    caller that passes it, and to no other; what a value of unknown origin
    does is what any closure code of its type does.  A function has an effect
    where the chain leads to an operation with it, or where one leads to a
    call of a parameter and the program gives the function an argument that
    has it.  Its witness is a shortest such chain.  A chain through a function
    value names the closure code the call enters.

    A computation is classified by an exhaustive match, so a computation
    added to the core IR is classified where it is added.  Opening a
    region, calls and every computation that builds no object have no
    effect of their own; a scoped call, which places what the driver lends
    in a region of its scope, has [Region_allocation]. *)

(** [Heap_allocation]: an object built in the collected heap: a closure,
    a constructor whose value is an object built from its payload, a ref
    or an array, or the objects of a received message.  [Region_allocation]:
    one of those placed in a region, or a scoped call.  [Waiting]: a receive, which waits while
    the mailbox is empty, or a sleep. *)
type kind = Heap_allocation | Region_allocation | Waiting

type call = Function_values.call = { callee : Core_name.func; span : Span.t }

(** [At]: with [at r] after the expression, as for a constructor.
    [In_function]: with the library function whose name ends in [In], as
    [Array.newIn] or [Process.receiveIn]. *)
type placed_by = At | In_function

(** Why a function has an effect: the calls from it, each made in the
    function the call before it enters (the first in the function itself),
    to the operation that has the effect, which [operation] describes (as
    ["the constructor ::"]) and [span] locates.  [calls] is empty where the
    function runs the operation itself.  Of a chain of more than
    [most_calls], [calls] are the first so many and [then_in] is the function
    that runs the operation.  [placed_by] is how a program
    writes the same operation so that it allocates in a region. *)
type witness = {
  calls : call list;
  then_in : Core_name.func option;
  operation : string;
  placed_by : placed_by;
  span : Span.t;
}

(** A chain can go through one function again and again and be longer than a
    program could list, so a witness has only so many calls. *)
val most_calls : int

(** The summaries of a program. *)
type t

(** [program layout checked] is the summary of every function of
    [checked], whose datatypes [layout] lays out.  [checked] is the
    validated program the locality rules accepted, the very value. *)
val program : Layout.t -> Core_check.t -> t

(** [steps t]: the derivations the summaries took, with [Function_values.steps].
    Many calls through values of a type with many codes cost their sum and
    never their product.  Counting tests hold it to that. *)
val steps : t -> int

(** [witness t func kind] is why [func] has [kind], where it has it:
    a shortest chain of calls to an operation with it; among chains as
    short, one that depends on the program alone.  [func] is a function of
    the summarized program. *)
val witness : t -> Core_name.func -> kind -> witness option

(** What forbids a function an effect: an annotation that it carries in its
    [Core_ir.func.annotations], or that a closure of it may be the callback of
    a scoped call of these operations, which may not wait while the driver
    lends. *)
type rule =
  | Annotated of Core_ir.effect_annotation
  | Callback_of of Device_kind.call list

(** [func] has [kind], which [rule] forbids, because of [witness]. *)
type violation = {
  func : Core_name.func;
  rule : rule;
  kind : kind;
  witness : witness;
}

(** [check layout checked] is every violation of the annotations the
    functions of [checked] carry, and of what its scoped calls ask of their
    callbacks, as [program] takes its arguments: in the
    order of the functions, then of [kind], each kind a function has
    reported once, at the first of its annotations that forbids it.  Each function holds its own annotations, so every instance
    lowering made of an annotated function is checked.  A closure code may be
    the callback of an operation where the value that a scoped call of the
    operation is given can be a closure of it ([Function_values.held]).  [checked] is summarized only when one of its functions
    carries an annotation or makes a scoped call. *)
val check : Layout.t -> Core_check.t -> violation list

(** Where the diagnostic of a violation stands: at the annotation, or at the
    function that may be the callback. *)
val place : violation -> Span.t

(** [describe violation] is the diagnostic without its location: the
    annotation or the operations that call back, then the path of calls from its
    function to the operation, and the operation's location, as in
    ["rx is annotated @noheap, but rx -> decode -> map -> the
    constructor :: allocates on the heap at a.sml:3:9"]. *)
val describe : violation -> string
