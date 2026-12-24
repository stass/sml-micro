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

    A {i site} of a callee is a plain call of it outside the guards of
    matches, in a function some entry reaches, where the callee is a
    function of its own and has no function that takes a region in its
    group.  It reaches itself through no function it names, or it is a loop
    (One_continuation.is_loop) that names itself in the calls of its rounds
    alone, which are no sites: a copy of it is a loop where the call stood.
    With [k] sites and a group of [s] nodes, the callee is chosen when
    [k * max (s - small) 0 <= spread], or [<= loops] for a loop, and then
    every site gets a copy.
    The functions are taken callee first, each once: when a callee is
    judged, the calls in its group already have their copies, so its size
    is what a copy of it makes.

    Match compilation copies a guard onto each path that reaches its rule,
    so before it no one knows how many calls a call in a guard will be.  In
    the program it makes, every copy of a guard stands where it runs and a
    call in it is a site.  So the pass runs on both: before, for the calls in
    bodies, whose matches are then compiled once in each copy, and after, for
    those in guards.

    A copy's constructs keep their places in the callee's source, and
    construction records the call the copy was entered by (Place), so a stop
    in a copy names what a stop in the function called would. *)

(** The constants of the rules, in nodes: a callee of at most [small] is
    copied at every site, and the copies of a larger one add at most
    [spread] beyond that size, all sites together, those of a loop [loops]
    and those of a head (below) [heads].  A copied loop saves one call for
    all its rounds, and a large one can push the values of its caller out of
    their slots, so it has less room than a function each call of which
    runs once. *)
type figures = { small : int; spread : int; loops : int; heads : int }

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
    it made, those inside copies included and each member of a group one;
    and the plain calls in the guards of matches, which it left. *)
type report = { callees : callee list; copies : int; in_guards : int }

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

(** {2 The first test of a function, made at the call}

    [fun f 0 = 1 | f n = n * f (n - 1)] enters a frame for [f 0] only to
    leave it.  Such a function is split: each arm of the match it ends with
    that does more than compute becomes a function of its own
    (Core_ir.arm_as_function), which the arm calls, and what is left, the
    function's {i head}, is copied for each call as a whole function is.
    So nothing is tested twice, and an arm that only computes is reached
    without a frame.

    A function of its own is split when

    - it takes no region, and everything that names it is a plain call
      outside every guard, so that nothing enters the head by a frame;
    - a run of it can be a tree of calls, many of which end at once: it
      calls itself at two places or more, or it and others reach each other,
      as a function does that a loop over its parts calls; and it is no loop
      itself (One_continuation.is_loop).  Where a call makes one more at
      most, only the last saves its frame, and each of the others pays for
      its result to go around the arm that returns;
    - its body only computes and then matches, and returns what the match
      gives: no call, no function value and no region block stands before
      the arms, and one arm at least only computes and does not
      fault;
    - each arm made a function takes the words a call can pass;
    - every function built in place in it is built in place still, where one
      that two arms end in would become a call, over its limits perhaps; and
    - with [k] calls and a head of [s] nodes, [k * max (s - small) 0 <= heads].

    A head calls the arms and nothing else, so one walk gives every call its
    copy. *)

type first_tests = Test_in_callee  (** the off switch *) | Test_at_call of figures

(** [with_first_tests switch names layout checked]: [checked], every
    function of which is reached ([reached]), with the functions the rule
    takes split, validated; [None] where it takes none. *)
val with_first_tests :
  first_tests -> Core_name.supply -> Layout.t -> Core_check.t -> Core_check.t option
