(** Match_check: exhaustiveness and redundancy of every match of a typed
    program (design 4: a non-exhaustive match is a build error, and
    redundant clauses are reported; design 8, step 2).  Each [case] and
    [fn], each function of a [fun] group or [val rec], and each [val]
    binding is a match; it must cover every value of its subject, and no
    rule or clause of it may be redundant. *)

type error = Match_check_types.error

(** How deep the search for an unmatched value may go: about one level
    for each node of the patterns it walks through. *)
val max_depth : int

(** The steps all the checks of one program may take together. *)
val max_steps : int

(** [program typed] is [Ok ()] when every match of [typed] is exhaustive
    and none has a redundant rule or clause, or the first refusal in
    source order: of a match, its exhaustiveness before the redundancy of
    its rules, in order, and before the matches inside it.  [typed] is
    what Infer.program answered for a program. *)
val program : Typed_tree.program -> (unit, error) result

(** A closed program the check accepted: the one way into the evaluator's
    write-back ([Write_back.program]), so no later stage sees a tree whose
    matches were never checked. *)
type checked

(** [closed program] is [program], checked as [program] above checks its
    tree, or the first refusal. *)
val closed : Infer.closed -> (checked, error) result

(** The closed program the check accepted. *)
val closed_program : checked -> Infer.closed

(** [describe error] is one line that says where and what, without a
    newline. *)
val describe : error -> string
