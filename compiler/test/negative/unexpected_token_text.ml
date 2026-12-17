(* expect-error: Lexer.token_kind *)
(* A syntax error names the kind of the token it met, never the token's
   text: an identifier or literal of the source reaches no diagnostic
   through it. *)

let raw : Parse_types.problem -> string = function
  | Parse_types.Unexpected (Parser.ALNUM name) -> name
  | _ -> ""
