(* Grammar_refusal: the forms the grammar reads only to refuse them,
   and the exception that carries a refusal from a semantic action of
   Parser to Parse, which owns the error path.

   Callers: Parser (raises), Parse (catches and describes). *)

type t =
  | Rebound_infix of Infix.t
  | Infix_clause of Infix.t
  | Constructor_op
  | Replication_parameters
  | Val_and_rec
  | Top_level_expression
  | Val_star_outside_let
  | Val_star_and
  | Val_star_rec
  | Region_limit_word of string
  | Guard_equality
  | Bit_format_unknown of string
  | Bit_format_sized of string
  | Bit_pad_unsized
  | Bit_max_word of { run : string; word : string }
  | Bit_size_operator of Infix.t
  | Bit_size_literal
  | Bit_pin_operator of Infix.t
  | Parse_arm_word of string
  | Parse_arm_shape of parse_arm
  | Parse_arm_repeated of { arm : parse_arm; first : Span.t }
  | Parse_arm_missing of parse_arm
  | Parse_arm_after_all

and parse_arm = Done_arm | Need_arm | Bad_arm

exception Refused of Span.t * t

let arm_word = function
  | Done_arm -> "Done"
  | Need_arm -> "Need"
  | Bad_arm -> "Bad"

let arm_of_word word =
  List.find_opt (fun arm -> arm_word arm = word) [ Done_arm; Need_arm; Bad_arm ]
