(* Grammar_refusal: the core forms the grammar reads only to refuse them,
   and the exception that carries a refusal from a semantic action of
   Parser to Parse, which owns the error path.

   Callers: Parser (raises), Parse (catches and describes). *)

type t =
  | Rebound_infix of Infix.t
  | Infix_clause of Infix.t
  | Constructor_op
  | Val_and_rec
  | Top_level_expression

exception Refused of Span.t * t
