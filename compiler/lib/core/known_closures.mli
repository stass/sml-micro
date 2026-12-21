(** Known_closures: which captured parameters of a core program hold a
    closure of one code on every path, and the calls through such closures
    made direct.

    A capture of one leaf is known to hold a closure of code [c] exactly
    when every plain [Call] and every [Fn] giving it a value gives a
    variable a [Fn] of [c] defines, or a captured parameter itself known to
    hold a closure of [c].  The answer is a fixpoint over the whole
    program, reached from "no value seen" upward, so a function passing its
    own capture on to itself, directly or through other functions, keeps
    it known; a capture no call or [Fn] ever reaches, and every capture of
    an entry, is not known.  A value a constant closure gives is known to
    hold its code as a [Fn]'s variable is.  A [Call_value] made direct,
    through a variable a [Fn] defines, a constant closure or a captured
    parameter known to hold a closure, becomes a [Call_with_environment]
    of that closure's code, with the value as its environment.

    The locality rules read a call of a known function as a direct call
    and any other call through its type, and they read the core program
    as it is validated: so before validation only a [Known_name] call is
    made direct ([program]), and after it the calls the driver names
    ([direct_calls]), every call through a known closure by default: that
    rewrite reads only the validated program, and a direct call costs no
    more than the call through the value.  The fixpoint is solved once,
    before validation; the rewrite after it reads the identities the
    validated program carries, which are the fixpoint's marks.

    The marks hold by construction: Core_check's [Known_closure] accepts
    every one, whatever order or number of copies the program's functions
    were lowered in, since each is derived from every site that passes the
    capture.  [program] ignores the [known] field of the input's captures
    and replaces it; the input's [Call_with_environment]s are kept as they
    are. *)

(** Which calls through a known closure are made direct: those whose
    [applied] is [Known_name], or every one. *)
type calls = Known_names | All

(** [program p]: [p] with each capture's [known] set as above and the
    calls whose [applied] is [Known_name] through known closures made
    direct.  Pure. *)
val program : Core_ir.program -> Core_ir.program

(** [direct_calls calls validated]: the validated program with the calls
    [calls] names through a closure of known code made direct, the code
    read by [Core_check.known_closure]; its captures' marks are kept.
    Every call it makes direct takes its environment from a value the
    checker knows to be a closure of the callee, so the rule
    [Known_closure] still holds.  Pure. *)
val direct_calls : calls -> Core_check.t -> Core_ir.program
