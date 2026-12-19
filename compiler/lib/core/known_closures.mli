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
    an entry, is not known.  Then every [Call_value] through a variable a
    [Fn] defines or a captured parameter known to hold a closure becomes a
    [Call_with_environment] of that closure's code, with the variable as
    its environment.

    The marks hold by construction: Core_check's [Known_closure] accepts
    every one, whatever order or number of copies the program's functions
    were lowered in, since each is derived from every site that passes the
    capture.  The [known] field of the input's captures is ignored and
    replaced; the input's [Call_with_environment]s are kept as they are. *)

(** [program p]: [p] with each capture's [known] set as above and the calls
    through known closures made direct.  Pure. *)
val program : Core_ir.program -> Core_ir.program
