(** The compiler's stages from source text to a checked slot assignment,
    for the tests of slot assignment, emission and effect summaries: each stage's refusal as
    the text of its diagnostic. *)

(** [typed program] is [program] typed and its matches checked, after the
    Basis when [basis] (default [false]). *)
val typed :
  ?basis:bool -> Ast.program -> (Match_check.checked, string) result

(** [accepted closed] is the layout of [closed] and the validated core
    program the locality rules accepted, before any optimization: the one
    the effect annotations are checked on.  Or the stage that refused
    [closed], its name first. *)
val accepted :
  Match_check.checked -> (Layout.t * Core_check.t, string) result

(** [decided closed] is the layout of [closed] and the validated core
    program SSA construction takes, the arity of known functions raised as
    [arity] says (default [Raise], the compiler's choice), or the stage
    that refused it, its name first. *)
val decided :
  ?arity:Arity_raising.switch ->
  Match_check.checked ->
  (Layout.t * Core_check.t, string) result

(** [compiled self closed] is the layout of [closed], the shapes of its
    objects and its validated SSA form, a self tail call built as [self]
    says and its switches folded as [switches] says (default [Fold], the
    compiler's choice), or the stage before slot assignment that refused it, its name first ("Ssa_check: ..." for the
    SSA checker). *)
val compiled :
  ?switches:Switch_folding.switch ->
  Ssa_build.self_tail_call ->
  Match_check.checked ->
  (Layout.t * Layout.shapes * Ssa_check.t, string) result
