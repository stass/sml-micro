(* Grammar_refusal: the forms the grammar reads only to refuse them,
   and the exception that carries a refusal from a semantic action of
   Parser to Parse, which owns the error path.

   Callers: Parser (raises), Parse (catches and describes). *)

type t =
  | Rebound_infix of Infix.t
  | Infix_clause of Infix.t
  | Constructor_op
  | Val_and_rec
  | Top_level_expression
  | Val_star_outside_let
  | Val_star_and
  | Val_star_rec
  | Region_limit_word of string
  | Guard_equality
  | Transparent_ascription
  | Datatype_specification
  | Structure_specification
  | Bit_format_unknown of string
  | Bit_format_sized of string
  | Bit_pad_unsized
  | Bit_max_word of { run : string; word : string }
  | Bit_size_operator of Infix.t
  | Bit_size_literal
  | Bit_literal_term
  | Bit_pin_operator of Infix.t

exception Refused of Span.t * t
