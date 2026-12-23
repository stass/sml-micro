(* Lexer: SMLMicro source text as tokens.

   The lexical rules are SML '97's (Definition, section 2), narrowed by
   SMLMicro: no exceptions, no fixity declarations, no equality type
   variables, and `<<` and `>>` are tokens of their own (bit syntax), as is
   `val*` when no other symbolic character follows it
   ([val_before_symbol]).  An unqualified identifier is classified once,
   in [classify_alnum] or
   [classify_symbolic]: an infix identifier becomes the token of its
   precedence level (Infix gives the fixed set), a reserved word its
   keyword token, a word SMLMicro leaves out its refusal, the name of an
   annotation its refusal as a reserved word, anything else an identifier.
   A qualified identifier whose last part is an infix identifier is
   refused ([qualified]); its last part is not classified further.
   `@` directly before the name of an annotation is that annotation
   (Annotation); every other `@` is list append.

   The lexer is quiet: it never raises, and a problem is an answer
   ([Problem]) that stops Parse.  Literals are read once into the values
   the tree keeps: an integer as its unsigned 64-bit magnitude (a larger
   one is a problem), a string with its escapes decoded and checked to be
   UTF-8 text, a character as its one byte.  A float literal keeps its
   text (SMLMicro rounds it into the format its type selects).

   Bounds: every rule consumes at least one byte or ends the text (the
   rule for `@` before a word gives the word back, so a byte is read at
   most twice), and the comment, string and gap rules are tail calls, so
   work is linear in the text and the native stack does not grow with it.

   Entry point: [token].  Caller: Parse. *)

{
type word =
  | Keyword of Parser.token
  | Refused_word of Lexer_types.refused
  | Unsupported_word of Lexer_types.unsupported
  | Annotation_word of Annotation.t
      (** a name that only an annotation, written `@name`, may use *)

type refused = Lexer_types.refused

type unsupported = Lexer_types.unsupported

type problem = Lexer_types.problem

type outcome = Lexer_types.outcome

(* The reserved words that are not infix identifiers: SML's, SMLMicro's
   own, the words of Standard ML that SMLMicro reserves but does not read,
   and the names of the annotations. *)
let reserved_words =
  List.map
    (fun annotation -> (Annotation.name annotation, Annotation_word annotation))
    Annotation.all
  @ [ ("and", Keyword Parser.AND);
    ("andalso", Keyword Parser.ANDALSO);
    ("as", Keyword Parser.AS);
    ("at", Keyword Parser.AT);
    ("case", Keyword Parser.CASE);
    ("datatype", Keyword Parser.DATATYPE);
    ("do", Keyword Parser.DO);
    ("else", Keyword Parser.ELSE);
    ("end", Keyword Parser.END);
    ("fn", Keyword Parser.FN);
    ("fun", Keyword Parser.FUN);
    ("if", Keyword Parser.IF);
    ("in", Keyword Parser.IN);
    ("let", Keyword Parser.LET);
    ("local", Keyword Parser.LOCAL);
    ("of", Keyword Parser.OF);
    ("op", Keyword Parser.OP);
    ("orelse", Keyword Parser.ORELSE);
    ("open", Keyword Parser.OPEN);
    ("parse", Keyword Parser.PARSE);
    ("rec", Keyword Parser.REC);
    ("region", Keyword Parser.REGION);
    ("sig", Keyword Parser.SIG);
    ("signature", Keyword Parser.SIGNATURE);
    ("struct", Keyword Parser.STRUCT);
    ("structure", Keyword Parser.STRUCTURE);
    ("then", Keyword Parser.THEN);
    ("type", Keyword Parser.TYPE);
    ("val", Keyword Parser.VAL);
    ("while", Keyword Parser.WHILE);
    ("with", Keyword Parser.WITH);
    ("withtype", Keyword Parser.WITHTYPE);
    ("exception", Refused_word Lexer_types.Exception_declaration);
    ("raise", Refused_word Lexer_types.Raise);
    ("handle", Refused_word Lexer_types.Handle);
    ("abstype", Refused_word Lexer_types.Abstype);
    ("infix", Refused_word Lexer_types.Fixity_declarations);
    ("infixr", Refused_word Lexer_types.Fixity_declarations);
    ("nonfix", Refused_word Lexer_types.Fixity_declarations);
    ("functor", Refused_word Lexer_types.Functors);
    ("sharing", Refused_word Lexer_types.Functors);
    ("eqtype", Keyword Parser.EQTYPE);
    ("include", Keyword Parser.INCLUDE);
    ("where", Unsupported_word Lexer_types.Where_type) ]

(* Runs of symbolic characters that are reserved, other than infix
   identifiers. *)
let reserved_symbols =
  [ (":", Keyword Parser.COLON);
    ("|", Keyword Parser.BAR);
    ("=>", Keyword Parser.DARROW);
    ("->", Keyword Parser.ARROW);
    ("#", Keyword Parser.HASH);
    (":>", Keyword Parser.SEAL);
    ("<<", Keyword Parser.LBITS);
    (">>", Keyword Parser.RBITS) ]

(* The token of an infix identifier carries its precedence level: SML's
   initial basis, which the grammar's precedence declarations order. *)
let infix_token (operator : Infix.t) : Parser.token =
  match operator with
  | Times -> STAR
  | Equal -> EQUALS
  | Cons -> CONS
  | Divide | Div | Mod -> INFIX7 operator
  | Plus | Minus | Concat -> INFIX6 operator
  | Append -> INFIXR5 operator
  | Not_equal | Less | Greater | Less_equal | Greater_equal ->
      INFIX4 operator
  | Assign | Compose -> INFIX3 operator
  | Before -> INFIX0 operator

let word_outcome word : outcome =
  match word with
  | Keyword token -> Token token
  | Refused_word construct -> Problem (Refused construct)
  | Unsupported_word construct -> Problem (Unsupported construct)
  | Annotation_word annotation -> Problem (Annotation_name annotation)

let classify table ~identifier name : outcome =
  match Infix.of_spelling name with
  | Some operator -> Token (infix_token operator)
  | None ->
      (match List.assoc_opt name table with
       | Some word -> word_outcome word
       | None -> Token (identifier name))

let classify_alnum name =
  classify reserved_words ~identifier:(fun x -> Parser.ALNUM x) name

let classify_symbolic run : outcome =
  classify reserved_symbols ~identifier:(fun x -> Parser.SYMBOLIC x) run

(* "A.B." is the qualifiers A and B. *)
let qualifiers_of path =
  List.filter (fun part -> part <> "") (String.split_on_char '.' path)

let long_name path name = { Ast.qualifiers = qualifiers_of path; name }

(* [magnitude prefix digits] reads digits in OCaml's notation for an
   unsigned 64-bit number ("0u" decimal, "0x" hexadecimal), which refuses a
   value above 2^64 - 1. *)
let magnitude prefix digits = Int64.of_string_opt (prefix ^ digits)

let integer_token make prefix digits : outcome =
  match magnitude prefix digits with
  | Some value -> Token (make value)
  | None -> Problem Integer_too_large

let int_literal ~negative prefix digits =
  integer_token
    (fun magnitude -> Parser.LITERAL (Ast.Int { negative; magnitude }))
    prefix
    digits

let word_literal prefix digits =
  integer_token (fun value -> Parser.LITERAL (Ast.Word value)) prefix digits

(* How a string or character literal's body ended. *)
type text_end =
  | Closed
  | Unterminated
  | Bad_escape  (** the span is the escape *)
  | Control_character  (** the span is the character *)

let string_literal text : outcome =
  match Source_text.of_utf_8 text with
  | Some text -> Token (LITERAL (Ast.String text))
  | None -> Problem Text_not_utf_8

let is_one_character text =
  String.length text > 0
  && String.is_valid_utf_8 text
  && Uchar.utf_decode_length (String.get_utf_8_uchar text 0)
     = String.length text

(* A character is 8 bits: its literal holds one byte after escapes.  A
   character outside ASCII, written as itself or as an escape, is several
   bytes, and is refused as such. *)
let char_literal text : outcome =
  if String.length text = 1 then
    Token (LITERAL (Ast.Char (Source_text.character text.[0])))
  else if is_one_character text then Problem Multibyte_character
  else Problem Not_one_character

(* The answer for a literal whose body [ended] as given: the token [make]
   builds from the decoded body, or the problem.  The span of a whole
   literal, and of an unterminated one, starts at its opening quote. *)
let finish_text lexbuf start ended buffer make : outcome =
  match ended with
  | Bad_escape -> Problem Invalid_escape
  | Control_character -> Problem Control_in_literal
  | Unterminated ->
      lexbuf.Lexing.lex_start_p <- start;
      Problem Unterminated_string
  | Closed ->
      lexbuf.Lexing.lex_start_p <- start;
      make (Buffer.contents buffer)

(* [add_decimal_escape buffer digits] adds the byte that the three digits
   of `\ddd` name, and is false when they name none (above 255). *)
let add_decimal_escape buffer digits =
  match int_of_string_opt digits with
  | Some code when code <= 255 ->
      Buffer.add_char buffer (Char.chr code);
      true
  | Some _ | None -> false

(* [add_unicode_escape buffer digits] adds the UTF-8 encoding of the code
   point that the four hexadecimal digits of `\uxxxx` name, and is false
   when it is no Unicode scalar value (a surrogate). *)
let add_unicode_escape buffer digits =
  match int_of_string_opt ("0x" ^ digits) with
  | Some code when Uchar.is_valid code ->
      Buffer.add_utf_8_uchar buffer (Uchar.of_int code);
      true
  | Some _ | None -> false

let is_identifier text =
  let letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false in
  let later = function '0' .. '9' | '_' | '\'' -> true | c -> letter c in
  text <> "" && letter text.[0] && String.for_all later text
  && Option.is_none (Infix.of_spelling text)
  && not (List.mem_assoc text reserved_words)

(* The answers of the rules' actions, with the types that resolve their
   constructors. *)
let emit (token : Parser.token) : outcome = Token token

let fail (problem : problem) : outcome = Problem problem

(* A qualified identifier, unless its last part is an infix identifier
   (`Int.+`, `List.@`), which SMLMicro refuses: an operator is written
   with `op`, or as the Basis function it names.  Every qualified name of
   the tree is built here, so none ends in an operator. *)
let qualified ~identifier path name =
  match Infix.of_spelling name with
  | Some operator -> fail (Qualified_operator { qualifiers = qualifiers_of path; operator })
  | None -> emit (identifier (long_name path name))

(* [give_back lexbuf ~kept token] ends the lexeme a rule matched after
   its first [kept] bytes, which [token] is, so the next token starts at
   the rest.  The lexeme keeps at least one byte, which makes progress. *)
let give_back (lexbuf : Lexing.lexbuf) ~kept token : outcome =
  let start = lexbuf.lex_start_p in
  lexbuf.lex_curr_pos <- lexbuf.lex_start_pos + kept;
  lexbuf.lex_curr_p <- { start with pos_cnum = start.pos_cnum + kept };
  Token token

(* `@` directly before a word is an annotation only when the word names one;
   before any other word it is list append, so `xs @ys` appends.  The rule
   that read `@` and the word then gives the word back. *)
let append_before_word lexbuf = give_back lexbuf ~kept:1 (infix_token Append)

(* `val*` is one token only when no other symbolic character follows the `*`;
   otherwise the text keeps SML's reading, `val` before a symbolic identifier,
   so `val*?` binds `*?`.  The rule that read `val*` and the next symbolic
   character gives back all but `val`. *)
let val_before_symbol lexbuf = give_back lexbuf ~kept:3 Parser.VAL

(* `<<` and `>>` delimit bit syntax and are tokens of their own: a run of
   symbolic characters that starts with one is that token, and the rule
   that read the run gives the rest back, so `<<^p:u8>>` opens with `<<`
   before `^` and `<<>>` is the empty binary.  So no identifier starts with
   either, and `x << 2` is a builder where an operand belongs. *)
let symbolic_run lexbuf run =
  if String.starts_with ~prefix:"<<" run then give_back lexbuf ~kept:2 Parser.LBITS
  else if String.starts_with ~prefix:">>" run then
    give_back lexbuf ~kept:2 Parser.RBITS
  else classify_symbolic run

let quoted spelling = "`" ^ spelling ^ "`"

let reserved_spelling token =
  let spells (_, word) =
    match word with
    | Keyword reserved -> reserved = token
    | Refused_word _ | Unsupported_word _ | Annotation_word _ -> false
  in
  match List.find_opt spells (reserved_words @ reserved_symbols) with
  | Some (spelling, _) -> quoted spelling
  | None -> "a reserved word"

(* A token's kind is the name a diagnostic gives it, built only from the
   fixed spellings above, never from the token's payload. *)
type token_kind = string

let token_kind (token : Parser.token) : token_kind =
  match token with
  | ALNUM _ | SYMBOLIC _ -> "an identifier"
  | LONG_ALNUM _ | LONG_SYMBOLIC _ -> "a qualified identifier"
  | TYVAR _ -> "a type variable"
  | LITERAL _ | NAT _ -> "a literal"
  | ANNOTATION annotation -> quoted (Annotation.spelling annotation)
  | INFIX7 operator
  | INFIX6 operator
  | INFIXR5 operator
  | INFIX4 operator
  | INFIX3 operator
  | INFIX0 operator ->
      quoted (Infix.spelling operator)
  | STAR -> quoted (Infix.spelling Times)
  | EQUALS -> quoted (Infix.spelling Equal)
  | CONS -> quoted (Infix.spelling Cons)
  | LPAREN -> quoted "("
  | RPAREN -> quoted ")"
  | LBRACKET -> quoted "["
  | RBRACKET -> quoted "]"
  | LBRACE -> quoted "{"
  | RBRACE -> quoted "}"
  | COMMA -> quoted ","
  | SEMICOLON -> quoted ";"
  | DOTS -> quoted "..."
  | UNDERSCORE -> quoted "_"
  | EOF -> "the end of the text"
  | VAL_STAR -> quoted "val*"
  | AND | ANDALSO | AS | AT | CASE | DATATYPE | DO | ELSE | END | EQTYPE | FN
  | FUN | IF | IN | INCLUDE | LET | LOCAL | OF | OP | OPEN | ORELSE | REC | REGION | SEAL
  | SIG | SIGNATURE | STRUCT | STRUCTURE | THEN | TYPE | VAL | WHILE
  | WITH | WITHTYPE | PARSE | COLON | BAR | ARROW | DARROW | HASH | LBITS
  | RBITS ->
      reserved_spelling token

let describe_kind (kind : token_kind) = kind
}

let newline = '\n' | "\r\n"
let blank = [' ' '\t' '\r' '\012']
let digit = ['0'-'9']
let hex = ['0'-'9' 'a'-'f' 'A'-'F']
let letter = ['a'-'z' 'A'-'Z']
let alnum_char = ['a'-'z' 'A'-'Z' '0'-'9' '_' '\'']
let alnum = letter alnum_char*
let symbolic_char =
  ['!' '%' '&' '$' '#' '+' '-' '/' ':' '<' '=' '>' '?' '@' '\\' '~' '`'
   '^' '|' '*']
let symbolic = symbolic_char+
let exponent = ['E' 'e'] '~'? digit+
let real = '~'? digit+ ('.' digit+ exponent? | exponent)

rule token = parse
  | blank+ { token lexbuf }
  | newline { Lexing.new_line lexbuf; token lexbuf }
  | "(*"
      { let start = lexbuf.lex_start_p in
        if comment 0 lexbuf then token lexbuf
        else (
          lexbuf.lex_start_p <- start;
          fail Unterminated_comment) }
  | '"'
      { let start = lexbuf.lex_start_p in
        let buffer = Buffer.create 16 in
        let ended = text_body buffer lexbuf in
        finish_text lexbuf start ended buffer string_literal }
  | "#\""
      { let start = lexbuf.lex_start_p in
        let buffer = Buffer.create 4 in
        let ended = text_body buffer lexbuf in
        finish_text lexbuf start ended buffer char_literal }
  | "#[" { fail (Refused Vector_literals) }
  | "''" alnum_char* { fail (Refused Equality_types) }
  | '\'' (alnum_char+ as name) { emit (TYVAR name) }
  | ['1'-'9'] digit* as digits
      { integer_token (fun value -> Parser.NAT value) "0u" digits }
  | digit+ as digits { int_literal ~negative:false "0u" digits }
  | '~' (digit+ as digits) { int_literal ~negative:true "0u" digits }
  | "0x" (hex+ as digits) { int_literal ~negative:false "0x" digits }
  | "~0x" (hex+ as digits) { int_literal ~negative:true "0x" digits }
  | "0w" (digit+ as digits) { word_literal "0u" digits }
  | "0wx" (hex+ as digits) { word_literal "0x" digits }
  | real as text { emit (LITERAL (Ast.Real text)) }
  | "val*" { emit VAL_STAR }
  | "val*" symbolic_char { val_before_symbol lexbuf }
  | alnum as name { classify_alnum name }
  | ((alnum '.')+ as path) (alnum as name)
      { qualified ~identifier:(fun n -> Parser.LONG_ALNUM n) path name }
  | ((alnum '.')+ as path) (symbolic as name)
      { qualified ~identifier:(fun n -> Parser.LONG_SYMBOLIC n) path name }
  | '@' (alnum as word)
      { match Annotation.of_name word with
        | Some annotation -> emit (ANNOTATION annotation)
        | None -> append_before_word lexbuf }
  | symbolic as run { symbolic_run lexbuf run }
  | '(' { emit LPAREN }
  | ')' { emit RPAREN }
  | '[' { emit LBRACKET }
  | ']' { emit RBRACKET }
  | '{' { emit LBRACE }
  | '}' { emit RBRACE }
  | ',' { emit COMMA }
  | ';' { emit SEMICOLON }
  | "..." { emit DOTS }
  | '_' { emit UNDERSCORE }
  | eof { emit EOF }
  | _ { fail Unexpected_character }

(* A comment, after its opening "(*"; comments nest.  True when it closes
   before the end of the text. *)
and comment depth = parse
  | "(*" { comment (depth + 1) lexbuf }
  | "*)" { if depth = 0 then true else comment (depth - 1) lexbuf }
  | newline { Lexing.new_line lexbuf; comment depth lexbuf }
  | eof { false }
  | _ { comment depth lexbuf }

(* The body of a string or character literal, after its opening quote,
   decoded into [buffer].  A literal stays on one line; a gap (a backslash,
   blanks and newlines, a backslash) continues it on the next. *)
and text_body buffer = parse
  | '"' { Closed }
  | "\\a" { Buffer.add_char buffer '\007'; text_body buffer lexbuf }
  | "\\b" { Buffer.add_char buffer '\b'; text_body buffer lexbuf }
  | "\\t" { Buffer.add_char buffer '\t'; text_body buffer lexbuf }
  | "\\n" { Buffer.add_char buffer '\n'; text_body buffer lexbuf }
  | "\\v" { Buffer.add_char buffer '\011'; text_body buffer lexbuf }
  | "\\f" { Buffer.add_char buffer '\012'; text_body buffer lexbuf }
  | "\\r" { Buffer.add_char buffer '\r'; text_body buffer lexbuf }
  | "\\\"" { Buffer.add_char buffer '"'; text_body buffer lexbuf }
  | "\\\\" { Buffer.add_char buffer '\\'; text_body buffer lexbuf }
  | "\\^" (['@'-'_'] as control)
      { Buffer.add_char buffer (Char.chr (Char.code control - 64));
        text_body buffer lexbuf }
  | '\\' (digit digit digit as digits)
      { if add_decimal_escape buffer digits then text_body buffer lexbuf
        else Bad_escape }
  | "\\u" (hex hex hex hex as digits)
      { if add_unicode_escape buffer digits then text_body buffer lexbuf
        else Bad_escape }
  | '\\' blank
      { if gap lexbuf then text_body buffer lexbuf else Bad_escape }
  | '\\' newline
      { Lexing.new_line lexbuf;
        if gap lexbuf then text_body buffer lexbuf else Bad_escape }
  | '\\' { Bad_escape }
  | newline | eof { Unterminated }
  | [' '-'~' '\128'-'\255'] as byte
      { Buffer.add_char buffer byte; text_body buffer lexbuf }
  | _ { Control_character }

(* The rest of a gap, after its first blank or newline.  True when the
   closing backslash ends it. *)
and gap = parse
  | blank+ { gap lexbuf }
  | newline { Lexing.new_line lexbuf; gap lexbuf }
  | '\\' { true }
  | "" { false }
