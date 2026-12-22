(** Match_compile: match compilation, a
    lowering pass.  It replaces every match of a validated core
    program by a decision: each rule's block becomes a join point, in rule
    order, whose parameters are the variables the rule's patterns bind,
    and a decision tree of switches on one leaf at a time jumps to the
    join point of the first rule that matches.  A bit pattern's fields are
    read, and their contents tested, by the tree (Bit_column) or by code
    of its rule (Bit_rule), whose values the join point takes from the
    rule's guard, after the variables of the patterns, or its block
    defines.  Nothing else changes, and a program after it
    holds no match.

    It decides nothing about coverage: the match check of typing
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

(** Who makes the loads and content checks of a bit pattern's fields at
    constant positions.  [Shared]: the tree, each once on a path, so rows
    whose patterns begin alike share them.  A match whose shared tree
    passes the limit, or takes more than twice the work of the tree
    [Each_rule] gives it, is compiled as with [Each_rule].  [Each_rule] is
    the off switch: each rule makes its own (Bit_rule).  Both select the
    same rule for every value, and neither changes how a view's length is
    tested. *)
type bit_tests = Shared | Each_rule

(** The work one match's tree may take to build, the compiler's limit: the
    cells of every row of every matrix the pass builds, with the tests the
    bit patterns in them have left undecided, the fields of a bit pattern
    where a row first holds it, the arguments of every jump, the bindings
    of the tree's steps and tests of contents, and the code of every copy
    of a guard.  A match built twice, its bit tests its rules' own and then
    shared, is counted afresh the second time, so it takes at most twice the
    limit. *)
val max_work : int

(** A refusal: the match the binding at [span] makes takes more than
    [limit] to compile, its bit tests shared or not (tracker [match_tree_limit]). *)
type error = { span : Span.t; limit : int }

(** [describe_error error] is the refusal as one line, without its span. *)
val describe_error : error -> string

(** [program names choice bit_tests ~limit checked] is [checked] with each match
    replaced by a decision, or the first match, in program order, whose
    work passes [limit].  A program is built with [max_work], the compiler's
    limit; any other figure is for a test that reads a match's count
    (compiled at its count, refused one below it).  [names] is the supply
    the program's variables come from; the payload variables of the
    switches are new ones from it. *)
val program :
  Core_name.supply ->
  column_choice ->
  bit_tests ->
  limit:int ->
  Core_check.t ->
  (Core_ir.program, error) result
