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

(** [is_identifier text] is whether [text] is one alphanumeric identifier that
    names what a program likes: no reserved word, no infix identifier. *)
val is_identifier : string -> bool

(** The kind of a token, such as an identifier or the reserved word
    [then]: what a syntax error keeps of the token it met.  It holds
    nothing of the token's payload, which may be text of the source. *)
type token_kind

val token_kind : Parser.token -> token_kind

(** [describe_kind kind] names [kind] for a diagnostic, such as "an
    identifier" or "`then`". *)
val describe_kind : token_kind -> string
