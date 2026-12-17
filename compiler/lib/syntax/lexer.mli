(** The lexer: source text as the tokens of Parser.  Its answers are the
    types of Lexer_types. *)

type refused = Lexer_types.refused

type unsupported = Lexer_types.unsupported

type problem = Lexer_types.problem

type outcome = Lexer_types.outcome

(** [token lexbuf] reads the next token, or the problem that stops the
    lexer, and leaves its span in [lexbuf]'s start and current positions:
    for an unterminated comment or string, the span starts where it does.
    At the end of the text it is [Token EOF].  Expects text that is valid
    UTF-8 (Parse checks it first): bytes above 127 are accepted only in
    comments and in string and character literals. *)
val token : Lexing.lexbuf -> outcome

(** [describe_token token] names the kind of [token] for a diagnostic,
    such as "an identifier" or "`then`".  It quotes nothing from the
    source. *)
val describe_token : Parser.token -> string
