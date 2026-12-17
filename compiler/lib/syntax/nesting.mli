(** The nesting bound of a syntax tree.

    Every later stage walks the tree recursively; the bound keeps those
    walks, and the native stack they use, within a fixed depth whatever the
    source is. *)

(** [beyond ~limit program] is the span of the first node, in source order,
    that stands more than [limit] nodes deep, if there is one.  Its own
    recursion stops at [limit]. *)
val beyond : limit:int -> Ast.program -> Span.t option
