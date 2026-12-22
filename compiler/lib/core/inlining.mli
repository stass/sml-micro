(** Inlining: a chosen call given its own copy of the function it calls.

    A copy has one call, so it has one continuation (One_continuation) and
    construction builds it as blocks of the function that holds the call,
    by the rule it builds every such function by.  The pass writes no body
    in place of a call: it makes copies, by the core IR's copy of a
    function, and names them in calls.

    What is copied is a function's group: the function and every function
    built in it, those built in place in the input and the copies its own
    calls were given.  Each call inside the group that names a member names
    that member's copy.

    A {i site} of a callee is a plain call of it outside every guard, in a
    function some entry reaches, where the callee is a function of its own,
    does not reach itself through the functions it names, and has no
    function that takes a region in its group.  With [k] sites and a group
    of [s] nodes, the callee is chosen when
    [k * max (s - small) 0 <= spread], and then every site gets a copy.
    The functions are taken callee first, each once: when a callee is
    judged, the calls in its group already have their copies, so its size
    is what a copy of it makes.

    A copy's constructs keep their places in the callee's source, and
    construction records the call the copy was entered by (Place), so a stop
    in a copy names what a stop in the function called would. *)

(** The two constants of the rule, in nodes: a callee of at most [small]
    is copied at every site, and the copies of a larger one add at most
    [spread] beyond that size, all sites together. *)
type figures = { small : int; spread : int }

(** The figures the compiler copies by, chosen from the steps the tuning
    programs of the benchmarks run and the code they take. *)
val chosen_figures : figures

(** Copies by the rule at the given figures, or the off switch,
    [Keep_calls], which keeps every call and leaves the program as it is. *)
type switch = Keep_calls | Copy_calls of figures

(** A callee with at least one site: its size as the rule counts it, one
    for each function of its group and each binding, pattern, field of a
    bit pattern and operand in them, or [None] where the count passed
    [small + spread] and stopped; its sites; and whether they got copies. *)
type callee = {
  name : Core_name.func;
  size : int option;
  sites : int;
  copied : bool;
}

(** What the pass did: the callees it judged, callee first, and the copies
    it made, those inside copies included and each member of a group one. *)
type report = { callees : callee list; copies : int }

(** [reached p]: [p] with the functions alone that an entry or a constant
    closure reaches, in their order, validated: the program with every call
    kept, and what copies are chosen on.  A function that never runs would
    count as a caller. *)
val reached : Core_check.t -> Core_check.t

(** [program switch names layout p]: [reached p] with the chosen calls
    given their copies, and what the pass did.  The copies stand after the
    other functions, in the order made, named from [names], the copy given
    to a call marked as one (Core_name.given_to_call).  Where nothing is
    copied, as under [Keep_calls], the program is [reached p].

    The output is validated, and the limits of a call hold in it as in [p]:
    a function over them that was built in place in [p] is built in place
    in the output, and so is each copy of it.  Either failing is a compiler
    error, raised through Internal_error. *)
val program :
  switch -> Core_name.supply -> Layout.t -> Core_check.t -> Core_check.t * report
