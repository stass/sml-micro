(* Parse: source text as a syntax tree, or the first error in it.

   The text is untrusted input, read in four steps, each of which stops at
   the first error it finds: the size bound ([check_size]); UTF-8
   validity ([check_utf_8]), so that the lexer sees only valid text; the
   lexer and the grammar together ([parse]), which Parse drives through
   Menhir's incremental interface so that a lexical problem and a syntax
   error take the same path; and the nesting bound ([check_nesting]), so
   that every later walk of the tree has a bounded depth.  A failed step
   raises the module's one exception, [Failed], caught in [program].

   Bounds: the text is at most [max_source_bytes]; the lexer and the
   parser's table engine run in time and memory linear in it, without
   recursion on the native stack; the tree is at most [max_nesting] deep.

   The grammar reads the core forms SMLMicro refuses only to refuse them:
   its semantic action raises Grammar_refusal.Refused, which [drive] turns
   into [Failed] at once, so a refusal takes the path of a syntax error.

   Entry points: [program], [describe].  Callers: tests; the front end. *)

type problem = Parse_types.problem

type error = Parse_types.error

exception Failed of error

module I = Parser.MenhirInterpreter

(* A source of SMLMicro is one file of an app or the Basis; a megabyte is
   far above any such file, and keeps the parser's memory, which is
   linear in the text, bounded. *)
let max_source_bytes = 1 lsl 20

(* Hand-written code nests a few dozen deep; the bound leaves room for
   generated code and keeps every recursive walk far from the stack's
   limit. *)
let max_nesting = 1000

let fail span problem = raise (Failed { Parse_types.span; problem })

let point file position = { Span.file; start = position; stop = position }

let text_start file = point file { Span.line = 1; column = 1 }

(* The line and column of the byte at [offset]. *)
let position_at text offset =
  let line = ref 1 and line_start = ref 0 in
  for index = 0 to offset - 1 do
    if text.[index] = '\n' then (
      incr line;
      line_start := index + 1)
  done;
  { Span.line = !line; column = offset - !line_start + 1 }

let check_size file text =
  if String.length text > max_source_bytes then
    fail (text_start file) Source_too_large

let rec first_invalid_utf_8 text offset =
  if offset >= String.length text then None
  else
    let decoded = String.get_utf_8_uchar text offset in
    if Uchar.utf_decode_is_valid decoded then
      first_invalid_utf_8 text (offset + Uchar.utf_decode_length decoded)
    else Some offset

let check_utf_8 file text =
  match first_invalid_utf_8 text 0 with
  | None -> ()
  | Some offset -> fail (point file (position_at text offset)) Invalid_utf_8

let lexeme_span lexbuf =
  Span.of_lexing (Lexing.lexeme_start_p lexbuf, Lexing.lexeme_end_p lexbuf)

(* The annotation [token] is, if it is one.  A search of the closed set,
   since a match on Parser.token with a wildcard would be fragile. *)
let annotation_of token =
  List.find_opt
    (fun annotation -> token = Parser.ANNOTATION annotation)
    Annotation.all

(* True when the next token of [lexbuf] may follow an annotation: `fun` or
   another annotation.  Read only once the parse has failed. *)
let annotation_follows lexbuf =
  match Lexer.token lexbuf with
  | Token token -> token = Parser.FUN || Option.is_some (annotation_of token)
  | Problem _ -> false

(* A syntax error at the token [current], offered after [previous].  An
   annotation and `fun` start a declaration in the same places, and after
   an annotation the grammar takes only another annotation or `fun`.  So
   an error right after an annotation means the annotation marks nothing,
   and so does an error at an annotation that `fun` does not follow; both
   are reported at the annotation, as misplaced.  An error at an
   annotation before `fun` is a declaration where none may start, reported
   as any unexpected token.  An error at one of SMLMicro's own reserved
   words (`at`, `region`, `parse`, and `with`, which SML reserves for the
   `abstype` that SMLMicro leaves out) says what the word is for, since a
   program ported from SML meets it where it names a value, constructor or
   type. *)
let syntax_error lexbuf ~previous ~current =
  let token, span = current in
  let misplaced =
    match (annotation_of token, previous) with
    | Some annotation, _ ->
        if annotation_follows lexbuf then None else Some (annotation, span)
    | None, Some (previous_token, previous_span) ->
        Option.map
          (fun annotation -> (annotation, previous_span))
          (annotation_of previous_token)
    | None, None -> None
  in
  let reserved_word : Parse_types.reserved_word option =
    if token = Parser.AT then Some At_word
    else if token = Parser.REGION then Some Region_word
    else if token = Parser.PARSE then Some Parse_word
    else if token = Parser.WITH then Some With_word
    else None
  in
  match (misplaced, reserved_word) with
  | Some (annotation, span), _ -> fail span (Misplaced_annotation annotation)
  | None, Some word -> fail span (Reserved_word word)
  | None, None -> fail span (Unexpected (Lexer.token_kind token))

(* The parser between tokens: it runs until it needs the next token, takes
   the whole text, or meets a token it cannot take, which is [current];
   [previous] is the token offered before [current], if any. *)
let rec drive lexbuf ~previous ~current checkpoint =
  match checkpoint with
  | I.InputNeeded _ -> offer lexbuf ~previous:(Some current) checkpoint
  | I.Shifting _ | I.AboutToReduce _ ->
      (match I.resume checkpoint with
      | resumed -> drive lexbuf ~previous ~current resumed
      | exception Grammar_refusal.Refused (span, form) ->
          fail span (Refused_form form))
  | I.HandlingError _ | I.Rejected -> syntax_error lexbuf ~previous ~current
  | I.Accepted program -> program

and offer lexbuf ~previous checkpoint =
  match Lexer.token lexbuf with
  | Problem problem -> fail (lexeme_span lexbuf) (Lexical problem)
  | Token token ->
      let supplied =
        (token, Lexing.lexeme_start_p lexbuf, Lexing.lexeme_end_p lexbuf)
      in
      drive
        lexbuf
        ~previous
        ~current:(token, lexeme_span lexbuf)
        (I.offer checkpoint supplied)

let parse ~path text =
  let lexbuf = Lexing.from_string text in
  Lexing.set_filename lexbuf path;
  offer lexbuf ~previous:None (Parser.Incremental.program lexbuf.lex_curr_p)

let check_nesting program =
  match Nesting.beyond ~limit:max_nesting program with
  | None -> ()
  | Some span -> fail span Too_deep

(* [path] becomes the lexer's file name, which every span the lexer and the
   grammar make carries, and [file] is the same string for the spans Parse
   makes itself: every span of the file shares the one value. *)
let read ~path text =
  let file = Source_text.path path in
  check_size file text;
  check_utf_8 file text;
  let program = parse ~path text in
  check_nesting program;
  program

let program ~path text =
  match read ~path text with
  | program -> Ok program
  | exception Failed error -> Error error

let refused_text : Lexer.refused -> string = function
  | Raise ->
      "SMLMicro has no exceptions, so no `raise`: return `Err` or `NONE` \
       for an expected failure, and apply `General.unreachable ()` in a \
       branch that cannot happen"
  | Handle ->
      "SMLMicro has no exceptions, so no `handle`: match the `result` or \
       `option` the operation returns with `case`"
  | Exception_declaration ->
      "SMLMicro has no exceptions, so no `exception` declaration: declare \
       a datatype that lists the errors, and return them in a `result`"
  | Abstype ->
      "SMLMicro has no `abstype`: declare the type in a structure with an \
       opaque signature (`:>`)"
  | Fixity_declarations ->
      "SMLMicro 0.1 has no fixity declarations: apply the function in \
       prefix form"
  | Functors ->
      "SMLMicro 0.1 has no functors or sharing constraints: write a \
       structure for each use"
  | Equality_types ->
      "SMLMicro has no equality type variables: use a type variable such \
       as `'a` and pass the comparison as a function"
  | Vector_literals ->
      "`#[` is not SMLMicro 0.1 syntax: write `vector [e1, ..., en]`"

(* An arm of `parse` as the form writes it, opening with its word. *)
let parse_arm_text (arm : Grammar_refusal.parse_arm) =
  Grammar_refusal.arm_word arm
  ^
  match arm with
  | Done_arm -> " used => ..."
  | Need_arm -> " k => ..."
  | Bad_arm -> " (reason, offset) => ..."

let parse_arms_text =
  String.concat ", "
    (List.map
       (fun arm -> "`" ^ parse_arm_text arm ^ "`")
       Grammar_refusal.[ Done_arm; Need_arm; Bad_arm ])

let refused_form_text ~here : Grammar_refusal.t -> string = function
  | Rebound_infix operator ->
      Printf.sprintf
        "`%s` is a fixed operator and cannot be rebound: bind a name of \
         your own instead"
        (Infix.spelling operator)
  | Infix_clause operator ->
      Printf.sprintf
        "`%s` is a fixed operator, so no infix-form clause defines it: name \
         a function of your own, as in `fun f (x, y) = ...`"
        (Infix.spelling operator)
  | Replication_parameters ->
      "a datatype replication writes no type parameters, since they are those \
       of the datatype it names: write `datatype t = datatype u`"
  | Constructor_op ->
      "SMLMicro has no `op` in a constructor binding: a datatype declares \
       no infix constructor, so write the name alone"
  | Val_and_rec ->
      "SMLMicro has no `rec` after `and` in a `val`: write the recursive \
       group as `fun ... and ...`"
  | Top_level_expression ->
      "SMLMicro has no bare top-level expression: write `val _ = e`"
  | Val_star_outside_let ->
      "`val*` stands only among the declarations of a `let`, which \
       passes its `Err` on; not at the top level, in a structure or in a \
       `local`: match the `result` with `case`"
  | Val_star_and ->
      "`and` does not join a `val*` to another binding: write consecutive \
       `val*` declarations"
  | Val_star_rec ->
      "`rec` does not follow `val*`: write consecutive `val*` \
       declarations, and a recursive function with `fun` before them"
  | Region_limit_word word ->
      Printf.sprintf
        "a `region` block names its bound with `limit`, not `%s`: write \
         `region r limit 256 in ... end`"
        word
  | Guard_equality ->
      "the guard of a `fun` clause ends at its first `=` outside \
       parentheses, and another `=` follows it: parenthesize a guard that \
       compares with `=`, as in `fun f x if (x = 0) = ...`, or a body that \
       does"
  | Bit_format_unknown ("f32" | "f64" | "real") ->
      "a float on the wire is an integer field of its width and byte order, \
       such as `u32le`, converted with `F32.fromBits` or `Real.fromBits` and \
       built from `toBits`"
  | Bit_format_unknown word ->
      Printf.sprintf
        "`%s` is no format: write `uN` or `iN` with a width from 1 to 64 and \
         an optional `le` or `be`, as in `u16le`, or `bytes`, `bits`, \
         `bytes(size)`, `bits(size)` or `pad(size)`"
        word
  | Bit_format_sized word ->
      Printf.sprintf
        "`%s` takes no size, its width is in its name: a run of bytes or \
         bits is `bytes(size)` or `bits(size)`"
        word
  | Bit_pad_unsized -> "`pad` takes its length in bits, as in `pad(4)`"
  | Bit_max_word { run; word } ->
      Printf.sprintf
        "a size names its bound with `max`, not `%s`: write `%s(n max 512)`"
        word run
  | Bit_size_operator operator ->
      Printf.sprintf
        "a size is computed with `+`, `-`, `*`, `div` and `mod`, not `%s`"
        (Infix.spelling operator)
  | Bit_size_literal ->
      "a size is computed in `int` from integer literals and names: write \
       the literal without its word or float form, as in `bytes(2)`"
  | Bit_pin_operator operator ->
      Printf.sprintf
        "`%s` does not begin a term: a term is a name, `_`, an integer \
         literal, a pin `^name` or a parenthesized expression"
        (Infix.spelling operator)
  | Parse_arm_word word ->
      Printf.sprintf
        "an arm of `parse` opens with `Done`, `Need` or `Bad`, not `%s`: the \
         arms are %s, in any order"
        word parse_arms_text
  | Parse_arm_shape arm ->
      Printf.sprintf
        "`%s` binds %s: write `%s`"
        (Grammar_refusal.arm_word arm)
        (match arm with
         | Done_arm | Need_arm -> "one name"
         | Bad_arm -> "a pair of names")
        (parse_arm_text arm)
  | Parse_arm_repeated { arm; first } ->
      Printf.sprintf
        "the `%s` arm of this `parse` is written twice, first at %s: each \
         arm stands once"
        (Grammar_refusal.arm_word arm)
        (Span.describe_from ~here first)
  | Parse_arm_missing arm ->
      Printf.sprintf
        "this `parse` has no `%s` arm, and the form needs all three: %s. \
         A `case`, `fn` or `parse` that ends an earlier arm takes the arms \
         after it, so parenthesize it"
        (Grammar_refusal.arm_word arm)
        parse_arms_text
  | Parse_arm_after_all ->
      "this `parse` already has its three arms, so this is a rule of an \
       enclosing `case`, `fn` or `parse`: a `parse` that ends a rule or an \
       arm takes the rules after it, so parenthesize it"

let unsupported_text : Lexer.unsupported -> string = function
  | Where_type ->
      "SMLMicro 0.1 has no `where type`: write the type out in the \
       signature as a manifest specification `type t = ty`, or ascribe the \
       signature transparently with `:` where the type is to stay visible"

(* What a program writes instead of a qualified operator name: the operator
   with `op`, or the Basis function it names. *)
let qualified_operator_replacement operator =
  let written = Infix.spelling operator in
  match Infix.meaning operator with
  | Constructor -> Printf.sprintf "write `op %s`" written
  | Operation _ ->
      Printf.sprintf
        "write `op %s`, annotated with its type where nothing else fixes it"
        written
  | Basis_function { structure; name } ->
      Printf.sprintf
        "write `%s.%s`, the function `%s` names"
        structure
        name
        written

(* What replaces an operator of SML's [Time], whose one type is a duration and
   an instant alike.  The plain operator would be wrong advice: neither
   [Time.duration] nor [Time.instant] has arithmetic or an order of its own. *)
let time_replacement qualifiers (operator : Infix.t) =
  match operator with
  | _ when not (List.equal String.equal qualifiers [ "Time" ]) -> None
  | Plus ->
      Some
        "`Time` adds no times; write `Time.deadline (Time.fromSeconds 5)` for the instant five \
         seconds from now"
  | Minus ->
      Some
        "`Time` does not give the time between two instants; `Time.compare` orders them, and \
         `Process.sendEvery` does something at every period"
  | Less | Greater | Less_equal | Greater_equal | Equal | Not_equal ->
      Some
        "write `Time.compare (a, b)`, which orders two instants, or `Time.reached t`, which \
         asks whether the instant `t` has come"
  | Times | Divide | Div | Mod | Concat | Cons | Append | Assign | Compose | Before -> None

let lexical_text : Lexer.problem -> string = function
  | Unexpected_character -> "a character that starts no token"
  | Unterminated_comment -> "a comment that is not closed"
  | Unterminated_string -> "a string that does not end on its line"
  | Invalid_escape -> "an escape that SML does not define"
  | Text_not_utf_8 -> "the escapes of this literal spell no UTF-8 text"
  | Control_in_literal ->
      "a control character in a literal: write it as an escape, such as \
       `\\t`"
  | Not_one_character ->
      "a character literal must hold exactly one character"
  | Multibyte_character ->
      "a character literal holds one 8-bit character, and this one takes \
       more than one byte in UTF-8: write it in a string literal, or a byte \
       as `\\ddd`; Unicode code points as characters come after SMLMicro \
       0.1"
  | Annotation_name annotation ->
      Printf.sprintf
        "`%s` is reserved for the effect annotation `%s`: choose another name"
        (Annotation.name annotation)
        (Annotation.spelling annotation)
  | Integer_too_large ->
      "an integer literal above 2^64 - 1, the largest of any integer type"
  | Qualified_operator { qualifiers; operator } ->
      "SMLMicro 0.1 has no qualified operator names: "
      ^ Option.value
          ~default:(qualified_operator_replacement operator)
          (time_replacement qualifiers operator)
  | Refused construct -> refused_text construct
  | Unsupported construct -> unsupported_text construct

let problem_text ~here : problem -> string = function
  | Source_too_large ->
      Printf.sprintf "a source larger than %d bytes" max_source_bytes
  | Invalid_utf_8 -> "a byte that is not UTF-8 text"
  | Lexical problem -> lexical_text problem
  | Unexpected kind ->
      "syntax error: " ^ Lexer.describe_kind kind ^ " is not expected here"
  | Misplaced_annotation annotation ->
      Printf.sprintf
        "`%s` is an effect annotation, which stands only before `fun`; to \
         append, write a blank after `@`"
        (Annotation.spelling annotation)
  | Reserved_word At_word ->
      "`at` is a reserved word, which places what an expression builds in \
       a region, as in `e at r`; as a name, choose another"
  | Reserved_word Region_word ->
      "`region` is a reserved word, which opens a region, as in `region r \
       limit n in e end`, and names the type of a region; as a name, choose \
       another"
  | Reserved_word Parse_word ->
      "`parse` is a reserved word, which opens the parse form, as in `parse \
       e with <<x:u8>> of Done n => ... | Need k => ... | Bad (r, i) => \
       ...`; as a name, choose another"
  | Reserved_word With_word ->
      "`with` is a reserved word, which stands only in the parse form, as \
       in `parse e with <<x:u8>> of ...`; SMLMicro has no `abstype`, and as \
       a name, choose another"
  | Refused_form form -> refused_form_text ~here form
  | Too_deep -> Printf.sprintf "nested more than %d deep" max_nesting

let describe ({ span; problem } : error) =
  Span.describe span ^ ": " ^ problem_text ~here:span problem
