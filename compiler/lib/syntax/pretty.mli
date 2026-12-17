(** The printer: a syntax tree as SMLMicro source text. *)

(** [program declarations] is source text that Parse reads back as the
    same tree, spans aside: one line for each declaration.  The text is
    ASCII: a byte of a literal that is not printable ASCII is written as an
    escape.  An operand that is itself an infix expression is written in
    parentheses, so the text does not depend on the operators'
    precedences.  The tree is walked recursively, so it must be no deeper
    than Parse.max_nesting, as every tree Parse returns is. *)
val program : Ast.program -> string
