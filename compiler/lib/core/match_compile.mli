(** Match_compile: match compilation (design 8, "Match compilation"), a
    pass of design 8 step 3.  It replaces every match of a validated core
    program by a decision: each rule's block becomes a join point, in rule
    order, whose parameters are the variables the rule's patterns bind,
    and a decision tree of switches on one leaf at a time jumps to the
    join point of the first rule that matches.  Nothing else changes, and
    a program after it holds no match.

    It decides nothing about coverage: the match check of design 8 step 2
    established that the rules of every match cover every value, so a
    value no rule matches is an internal error (Internal_error).

    Its result is not validated: Core_check is the only way to a validated
    program, and a program it refuses is a compiler error. *)

(** Which column a switch tests, among those the first row left tests.
    [Heuristic] takes the one the longest run of rows from the top tests,
    then the one with fewest cases, then the leftmost (Maranget's "p",
    "b" and leftmost order); [Leftmost] takes the leftmost, and is the
    off switch of the optimization.  Both select the same rule for every
    value. *)
type column_choice = Heuristic | Leftmost

(** The work one match's tree may take to build: the cells of every row
    of every matrix the pass builds and the arguments of every jump. *)
val max_work : int

(** A refusal: the match the binding at [span] makes takes more than
    [max_work] to compile (tracker [match_tree_limit]). *)
type error = { span : Span.t }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [program names choice checked] is [checked] with each match replaced
    by a decision, or the first match, in program order, over
    [max_work].  [names] is the supply the program's variables come from;
    the payload variables of the switches are new ones from it. *)
val program :
  Core_name.supply ->
  column_choice ->
  Core_check.t ->
  (Core_ir.program, error) result
