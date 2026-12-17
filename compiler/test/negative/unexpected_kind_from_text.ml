(* expect-error: This constant has type string *)
(* A token kind is made only by Lexer.token_kind, from fixed spellings:
   a syntax error cannot carry text of the source as its kind. *)

let from_text : Parse_types.problem = Parse_types.Unexpected "x"
