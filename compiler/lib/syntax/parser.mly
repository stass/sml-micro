(* Parser: the grammar of SMLMicro's core language: SML '97's
   core without exceptions and without fixity declarations.

   Input: the tokens of Lexer, with their positions.  Output: the
   declarations of one source text as an Ast.program, every node with its
   span.  Parse drives the parser through Menhir's incremental interface
   (the table back end, see the dune stanza) and owns the error path: a
   semantic action fails only by refusing a form ([refuse]).

   Effect annotations stand only before `fun` ([annotation]); the grammar
   has no other place for one, so an annotation elsewhere is a syntax
   error, which Parse words as a misplaced annotation.

   The grammar also reads the SML core forms that SMLMicro refuses, each
   only far enough to refuse it at its exact span (Grammar_refusal): a
   binding of an infix identifier ([binder]), an infix-form `fun` clause,
   `op` or an infix identifier as a constructor in a `datatype`, `rec`
   after `and` in a `val`, and a bare expression at the top level.

   `val*` stands only among the declarations of a `let` ([let_decs]); the
   other lists of declarations, at the top level, in a structure and in a
   `local`, read one only to refuse it ([misplaced_val_star]).  A `let` with a
   `val*` becomes the [Ast.Val_star] that scopes over what follows it
   ([let_scope]).

   The grammar is SML's, stratified where SML stratifies (types: arrow,
   tuple, application, atom; patterns: constraint and layering, `::`,
   constructor application, atom; expressions: keyword forms, infix,
   application, atom).  The infix identifiers are fixed (Infix), and the
   lexer gives each its precedence level as its token, so the levels below
   are SML's initial basis.  Every conflict of the automaton is resolved by
   the declarations below; each of them answers one question:

   - below_BAR < BAR: a match, or the clauses of a `fun`, extend as far
     right as they can, so a `|` after a nested `case` or `fn` continues
     the innermost match, as in SML.
   - DARROW, DO, ELSE < ORELSE < ANDALSO < COLON, AT: the bodies of `fn`,
     `while` and `if` extend as far right as they can (`if a then b else
     c : t` constrains `c`), and `:` binds tighter than `andalso`, which
     binds tighter than `orelse`; `e at r` binds as `e : t` does.
   - below_COLON < COLON: in a pattern, `x : t` is read as the start of
     the layered pattern `x : t as p` (shift), which yields the same tree
     as a constraint of `x` when no `as` follows; and the pattern after
     `as` extends as far right as it can (`x as p : t` constrains `p`).
   - INFIX0 < INFIX3 < INFIX4, EQUALS < INFIXR5, CONS < INFIX6 < INFIX7,
     STAR: SML's precedences 0 to 7, all left-associative except `::` and
     `@`.
   - below_CONS < CONS: at the start of a `fun` clause, `(p :: ...` is
     read as the infix-form clause that would define `::`, which is
     refused (shift), rather than as a parenthesized pattern, which there
     could only be the left operand of another infix-form clause.

   Entry point: [program].  Caller: Parse. *)

%{
let node loc desc = { Ast.desc; span = Span.of_lexing loc }

let unqualified name = { Ast.qualifiers = []; name }

let infix loc operator left right =
  node loc (Ast.Infix { operator; left; right })

let label_of_nat magnitude = Printf.sprintf "%Lu" magnitude

let refuse loc form =
  raise (Grammar_refusal.Refused (Span.of_lexing loc, form))

(* An arm of `parse` as written, before its word is known to be one of
   the three: the word, its binders, one name or a pair, and its body.
   [head] runs from the word to the binders' end. *)
type written_arm = {
  word : string;
  word_at : Lexing.position * Lexing.position;
  head : Lexing.position * Lexing.position;
  binders : parse_binders;
  body : Ast.exp;
}

and parse_binders =
  | One of Ast.arm_binder
  | Pair of Ast.arm_binder * Ast.arm_binder

(* The parse form from its arms in the order written.  The arms are read
   as `case` reads its rules, so any order parses; here each word must be
   one of the three and stand once, in source order, and then every arm
   must be present with its shape: one binder for `Done` and `Need`, a
   pair for `Bad`.  An arm after all three is a rule the form took from an
   enclosing `case`, `fn` or `parse`, and is refused as such. *)
let parse_form loc subject layout (written : written_arm list) =
  let module R = Grammar_refusal in
  let take seen (arm : written_arm) =
    if List.length seen = 3 then refuse arm.head R.Parse_arm_after_all;
    let kind =
      match R.arm_of_word arm.word with
      | Some kind -> kind
      | None -> refuse arm.word_at (R.Parse_arm_word arm.word)
    in
    match List.assoc_opt kind seen with
    | Some (first : written_arm) ->
        refuse arm.head
          (R.Parse_arm_repeated { arm = kind; first = Span.of_lexing first.head })
    | None -> (kind, arm) :: seen
  in
  let arms = List.fold_left take [] written in
  let arm kind =
    match List.assoc_opt kind arms with
    | Some arm -> arm
    | None -> refuse loc (R.Parse_arm_missing kind)
  in
  let single kind =
    let arm = arm kind in
    match arm.binders with
    | One binder -> (binder, arm.body)
    | Pair _ -> refuse arm.head (R.Parse_arm_shape kind)
  in
  let pair kind =
    let arm = arm kind in
    match arm.binders with
    | Pair (first, second) -> (first, second, arm.body)
    | One _ -> refuse arm.head (R.Parse_arm_shape kind)
  in
  let used, on_done = single R.Done_arm in
  let need, on_need = single R.Need_arm in
  let reason, offset, on_bad = pair R.Bad_arm in
  node loc
    (Ast.Parse
       { subject; layout; used; on_done; need; on_need; reason; offset; on_bad })

(* The format a word spells, with the size in its parentheses: [u16le] is
   an unsigned integer 16 bits wide in little-endian order, the width read
   as written for the layout check to bound; [bytes], [bits] and [pad]
   take a size, which [pad] needs. *)
let bit_format loc word sized : Ast.format Ast.node =
  let integer signed width_text endian =
    if width_text <> ""
       && String.for_all (fun c -> c >= '0' && c <= '9') width_text
    then
      Option.map
        (fun width -> Ast.Integer_format { signed; width; endian })
        (int_of_string_opt width_text)
    else None
  in
  let integer_spelling () =
    let length = String.length word in
    let signed = word.[0] = 'i' in
    if word.[0] <> 'u' && not signed then None
    else if length > 3 && String.ends_with ~suffix:"le" word then
      integer signed (String.sub word 1 (length - 3)) Ast.Little_endian
    else if length > 3 && String.ends_with ~suffix:"be" word then
      integer signed (String.sub word 1 (length - 3)) Ast.Big_endian
    else integer signed (String.sub word 1 (length - 1)) Ast.Big_endian
  in
  let run run =
    match (run, sized) with
    | Ast.Pad_run, None -> refuse loc Grammar_refusal.Bit_pad_unsized
    | (Ast.Bytes_run | Ast.Bits_run), None ->
        Ast.Run_format { run; size = None; max = None }
    | _, Some (size, max) -> Ast.Run_format { run; size = Some size; max }
  in
  let format =
    match word with
    | "bytes" -> run Ast.Bytes_run
    | "bits" -> run Ast.Bits_run
    | "pad" -> run Ast.Pad_run
    | _ ->
        (match (integer_spelling (), sized) with
         | Some format, None -> format
         | Some _, Some _ -> refuse loc (Grammar_refusal.Bit_format_sized word)
         | None, _ -> refuse loc (Grammar_refusal.Bit_format_unknown word))
  in
  node loc format

let size_operator loc (operator : Infix.t) : Ast.size_operator =
  match operator with
  | Plus -> Size_add
  | Minus -> Size_sub
  | Times -> Size_mul
  | Div -> Size_div
  | Mod -> Size_mod
  | Equal | Cons | Divide | Concat | Append | Not_equal | Less | Greater
  | Less_equal | Greater_equal | Assign | Compose | Before ->
      refuse loc (Grammar_refusal.Bit_size_operator operator)

let size_operation loc operator left right =
  let operator = size_operator loc operator in
  node loc (Ast.Size_operation { operator; left; right })

(* A bit pattern holds no expression: a parenthesized term keeps only its
   place, for the layout check to refuse. *)
let pattern_segment (segment : Ast.exp Ast.segment) : unit Ast.segment =
  let term : unit Ast.term =
    match segment.term.desc with
    | Term_name name -> Term_name name
    | Term_skip -> Term_skip
    | Term_literal literal -> Term_literal literal
    | Term_pin name -> Term_pin name
    | Term_expression _ -> Term_expression ()
    | Term_string -> Term_string
  in
  { term = { segment.term with desc = term }; format = segment.format }

(* A value identifier as the grammar reads it, before it knows whether the
   identifier binds or names: a name, or an infix identifier written with
   `op`, which stays its operator.  No production turns an operator into a
   name, so none can bind one. *)
type 'name value_identifier = Identifier of 'name | Op of Infix.t

(* The name in a position where an identifier binds: a binding position,
   or a whole pattern, which binds its name unless it names a constructor
   (no operator names a nullary one).  `op` before an infix identifier
   there would rebind a fixed operator. *)
let binder loc = function
  | Identifier name -> name
  | Op operator -> refuse loc (Grammar_refusal.Rebound_infix operator)

(* [leading_equality start exp]: [exp], whose text starts at [start], opens
   with an operand of `=` outside parentheses, as the body `0 = r` of
   `fun f x if x = 0 = r` does once the guard has ended at the first `=`.
   The node of a parenthesized expression starts after its `(`, so the
   walk down the left operands stops at one. *)
let rec leading_equality (start : Span.position) (exp : Ast.exp) =
  Int.equal exp.span.start.line start.line
  && Int.equal exp.span.start.column start.column
  &&
  match exp.desc with
  | Infix { operator; left; _ } -> (
      match operator with
      | Equal -> true
      | Times | Divide | Div | Mod | Plus | Minus | Concat | Cons | Append
      | Not_equal | Less | Greater | Less_equal | Greater_equal | Assign
      | Compose | Before ->
          leading_equality start left)
  | Andalso { left; _ }
  | Orelse { left; _ }
  | Constraint { exp = left; _ }
  | At { exp = left; _ } ->
      leading_equality start left
  | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
  | List _ | Record _ | Let _ | Val_star _ | Apply _ | If _ | While _
  | Case _ | Fn _ | Region _ | Bits _ | Parse _ ->
      false

(* A declaration of a `let`: an ordinary one, or a `val*`. *)
type let_dec = Dec of Ast.dec | Star of Ast.val_binding Ast.node

let let_dec_span = function
  | Dec { span; _ } | Star { span; _ } -> span

(* [let_scope span items body] is the `let` of the declarations [items] and
   [body], at [span]: the declarations before the first `val*` as a [Let]
   around that `val*`, which scopes over the declarations after it and the
   body, built the same way.  A node made here spans from its first
   declaration to the end of the `let`, and the outermost one the whole
   `let`, which is a [Val_star] alone when a `val*` comes first. *)
let rec let_scope (span : Span.t) items (body : Ast.exp) : Ast.exp =
  let rec split before = function
    | [] -> (List.rev before, None)
    | Dec dec :: items -> split (dec :: before) items
    | Star star :: items -> (List.rev before, Some (star, items))
  in
  match split [] items with
  | decs, None -> { desc = Ast.Let { decs; body }; span }
  | [], Some (star, after) ->
      { desc = scoped_val_star span star after body; span }
  | decs, Some (star, after) ->
      let from_star = { star.span with stop = span.stop } in
      let body =
        { Ast.desc = scoped_val_star span star after body; span = from_star }
      in
      { desc = Ast.Let { decs; body }; span }

and scoped_val_star span (star : Ast.val_binding Ast.node) after body =
  let rest =
    match after with
    | [] -> body
    | first :: _ ->
        let_scope { (let_dec_span first) with stop = span.stop } after body
  in
  Ast.Val_star
    { pattern = star.desc.pattern; definition = star.desc.definition; rest }
%}

%token <string> ALNUM SYMBOLIC TYVAR
%token <Ast.long_name> LONG_ALNUM LONG_SYMBOLIC
%token <Ast.literal> LITERAL
%token <Annotation.t> ANNOTATION
%token <Int64.t> NAT
%token <Infix.t> INFIX7 INFIX6 INFIXR5 INFIX4 INFIX3 INFIX0
%token STAR EQUALS CONS
%token AND ANDALSO AS CASE DATATYPE DO ELSE END FN FUN IF IN LET LOCAL OF
%token AT REGION PARSE WITH
%token EQTYPE INCLUDE OP OPEN ORELSE REC SEAL SIG SIGNATURE STRUCT STRUCTURE THEN TYPE VAL
%token VAL_STAR WHILE
%token WITHTYPE
%token LPAREN RPAREN LBRACKET RBRACKET LBRACE RBRACE
%token COMMA COLON SEMICOLON DOTS UNDERSCORE BAR ARROW DARROW HASH
%token LBITS RBITS
%token EOF

%nonassoc below_BAR
%nonassoc BAR
%nonassoc DARROW DO ELSE
%right ORELSE
%right ANDALSO
%nonassoc below_COLON
%left COLON AT
%left INFIX0
%left INFIX3
%left INFIX4 EQUALS
%nonassoc below_CONS
%right INFIXR5 CONS
%left INFIX6
%left INFIX7 STAR

%start <Ast.program> program

%%

program:
  | ds = top_decs EOF { ds }

(* The declarations of a program.  Where SML reads an expression as the
   declaration `val it = e`, first or after `;`, the expression is refused
   once it ends ([top_exp]), so the alternative that starts with it never
   completes.  After a declaration, an expression continues the last one,
   as in SML. *)
top_decs:
  | ds = top_decs_after_dec { ds }
  | top_exp ds = top_decs_after_dec { ds }

top_decs_after_dec:
  | (* none *) { [] }
  | d = dec ds = top_decs_after_dec { d :: ds }
  | d = signature_dec ds = top_decs_after_dec { d :: ds }
  | misplaced_val_star ds = top_decs_after_dec { ds }
  | SEMICOLON ds = top_decs { ds }

top_exp:
  | exp { refuse $loc Grammar_refusal.Top_level_expression }

(* Names *)

(* A value identifier as a binder or an unqualified use: alphanumeric or
   symbolic, with or without `op`, or an infix identifier written with
   `op`, which is its operator.  The lexer gives no infix identifier as
   ALNUM or SYMBOLIC. *)
vid:
  | x = ALNUM { Identifier x }
  | x = SYMBOLIC { Identifier x }
  | OP x = ALNUM { Identifier x }
  | OP x = SYMBOLIC { Identifier x }
  | OP o = operator { Op o }

long_vid:
  | v = vid %prec below_COLON
      { match v with
        | Identifier x -> Identifier (unqualified x)
        | Op operator -> Op operator }
  | n = LONG_ALNUM { Identifier n }
  | n = LONG_SYMBOLIC { Identifier n }

long_tycon:
  | x = ALNUM { unqualified x }
  | n = LONG_ALNUM { n }

label:
  | x = ALNUM { x }
  | n = NAT { label_of_nat n }

literal:
  | l = LITERAL { l }
  | n = NAT { Ast.Int { negative = false; magnitude = n } }

%inline tyvars:
  | (* none *) { [] }
  | vs = tyvar_seq { vs }

tyvar_seq:
  | v = TYVAR { [ v ] }
  | LPAREN vs = separated_nonempty_list(COMMA, TYVAR) RPAREN { vs }

(* Types *)

ty:
  | t = tuple_ty { t }
  | domain = tuple_ty ARROW range = ty
      { node $loc (Ast.Ty_arrow { domain; range }) }

tuple_ty:
  | t = marked_ty { t }
  | t = marked_ty STAR ts = separated_nonempty_list(STAR, marked_ty)
      { node $loc (Ast.Ty_tuple (t :: ts)) }

(* [local] binds as a type constructor does: [local int array] marks
   [int array], and [local bytes * int] marks [bytes] alone. *)
marked_ty:
  | t = app_ty { t }
  | LOCAL t = marked_ty { node $loc (Ast.Ty_local t) }

app_ty:
  | t = atomic_ty { t }
  | arg = app_ty con = long_tycon
      { node $loc (Ast.Ty_con { args = [ arg ]; con }) }
  | LPAREN t = ty COMMA ts = separated_nonempty_list(COMMA, ty) RPAREN
    con = long_tycon
      { node $loc (Ast.Ty_con { args = t :: ts; con }) }

atomic_ty:
  | v = TYVAR { node $loc (Ast.Ty_var v) }
  | con = long_tycon { node $loc (Ast.Ty_con { args = []; con }) }
  | REGION { node $loc (Ast.Ty_con { args = []; con = unqualified "region" }) }
  | LPAREN t = ty RPAREN { t }
  | LBRACE fs = separated_list(COMMA, ty_field) RBRACE
      { node $loc (Ast.Ty_record fs) }

ty_field:
  | label = label COLON value = ty { { Ast.label; value } }

(* Patterns *)

pat:
  | p = cons_pat { p }
  | pat = pat COLON ty = ty { node $loc (Ast.Pat_constraint { pat; ty }) }
  | alias = vid AS pat = pat %prec below_COLON
      { let alias = binder $loc(alias) alias in
        node $loc (Ast.Pat_as { alias; pat }) }
  | alias = vid COLON ty = ty AS pat = pat %prec below_COLON
      { let alias = binder $loc(alias) alias in
        let layered = node $loc (Ast.Pat_as { alias; pat }) in
        node $loc (Ast.Pat_constraint { pat = layered; ty }) }
  | name = vid COLON ty = ty
      { let name = binder $loc(name) name in
        let pat = node $loc(name) (Ast.Pat_name (unqualified name)) in
        node $loc (Ast.Pat_constraint { pat; ty }) }

cons_pat:
  | p = app_pat { p }
  | head = app_pat CONS tail = cons_pat
      { node $loc (Ast.Pat_cons { head; tail }) }

app_pat:
  | p = atomic_pat %prec below_CONS { p }
  | con = long_vid arg = atomic_pat
      { match con with
        | Identifier con -> node $loc (Ast.Pat_con { con; arg })
        | Op operator -> node $loc (Ast.Pat_op_con { operator; arg }) }

atomic_pat:
  | UNDERSCORE { node $loc Ast.Pat_wildcard }
  | l = literal { node $loc (Ast.Pat_literal l) }
  | n = long_vid { node $loc (Ast.Pat_name (binder $loc n)) }
  | LPAREN RPAREN { node $loc (Ast.Pat_tuple []) }
  | LPAREN p = pat RPAREN { p }
  | LPAREN p = pat COMMA ps = separated_nonempty_list(COMMA, pat) RPAREN
      { node $loc (Ast.Pat_tuple (p :: ps)) }
  | LBRACKET ps = separated_list(COMMA, pat) RBRACKET
      { node $loc (Ast.Pat_list ps) }
  | LBRACE RBRACE
      { node $loc (Ast.Pat_record { fields = []; flexible = false }) }
  | LBRACE fs = pat_fields RBRACE
      { let (fields, flexible) = fs in
        node $loc (Ast.Pat_record { fields; flexible }) }
  | LBITS segments = separated_list(COMMA, segment) RBITS
      { node $loc (Ast.Pat_bits (List.map pattern_segment segments)) }

pat_fields:
  | DOTS { ([], true) }
  | f = pat_field { ([ f ], false) }
  | f = pat_field COMMA rest = pat_fields
      { let (fields, flexible) = rest in (f :: fields, flexible) }

(* A field is `lab = pat`, or SML's abbreviation `x [: t] [as p]`, which
   stands for `x = x [: t] [as p]`. *)
pat_field:
  | label = label EQUALS value = pat { { Ast.label; value } }
  | x = ALNUM
      { { Ast.label = x;
          value = node $loc (Ast.Pat_name (unqualified x)) } }
  | x = ALNUM COLON ty = ty
      { let pat = node $loc(x) (Ast.Pat_name (unqualified x)) in
        { Ast.label = x; value = node $loc (Ast.Pat_constraint { pat; ty }) } }
  | x = ALNUM AS pat = pat
      { { Ast.label = x; value = node $loc (Ast.Pat_as { alias = x; pat }) } }
  | x = ALNUM COLON ty = ty AS pat = pat
      { let layered = node $loc (Ast.Pat_as { alias = x; pat }) in
        { Ast.label = x;
          value = node $loc (Ast.Pat_constraint { pat = layered; ty }) } }

(* Expressions *)

(* An expression is [exp_over(infix_exp)].  A guard of a `fun` clause is
   [exp_over(guard_infix_exp)], the same grammar whose infix chains have
   no `=`: it ends at the first `=` that no bracketing form (parentheses,
   `let` ... `end`, `if` ... `then`, `case` ... `of`) encloses, the
   clause's own.  The two are distinct nonterminals, so their automaton
   states stay apart and `=` after an expression ends one only in a
   guard.  Only the parts that extend to the right take the parameter;
   the parts a keyword closes are whole expressions. *)
exp:
  | e = exp_over(infix_exp) { e }

guard_exp:
  | e = exp_over(guard_infix_exp) { e }

exp_over(operand):
  | e = operand { e }
  | exp = exp_over(operand) COLON ty = ty
      { node $loc (Ast.Constraint { exp; ty }) }
  | exp = exp_over(operand) AT region = ALNUM
      { node $loc (Ast.At { exp; region }) }
  | left = exp_over(operand) ANDALSO right = exp_over(operand)
      { node $loc (Ast.Andalso { left; right }) }
  | left = exp_over(operand) ORELSE right = exp_over(operand)
      { node $loc (Ast.Orelse { left; right }) }
  | IF condition = exp THEN consequent = exp ELSE
    alternative = exp_over(operand)
      { node $loc (Ast.If { condition; consequent; alternative }) }
  | WHILE condition = exp DO body = exp_over(operand)
      { node $loc (Ast.While { condition; body }) }
  | CASE subject = exp OF rules = rules(exp_over(operand))
      { node $loc (Ast.Case { subject; rules }) }
  | FN rules = rules(exp_over(operand)) { node $loc (Ast.Fn rules) }
  | PARSE subject = exp WITH layout = parse_layout OF
    arms = parse_arms(exp_over(operand))
      { parse_form $loc subject layout arms }

parse_layout:
  | LBITS segments = separated_list(COMMA, segment) RBITS
      { node $loc (List.map pattern_segment segments) }

(* The arms of `parse`, read as the rules of a `case`: every body takes
   the enclosing expression's grammar, and a `case` or `fn` that ends an
   arm takes the arms after it, which leaves the form without them, so it
   is refused, never read as a shorter form.  The word that opens an arm
   is not reserved, since only its place decides it, as `limit` after
   `region r`. *)
parse_arms(body):
  | arm = parse_arm(body) %prec below_BAR { [ arm ] }
  | arm = parse_arm(body) BAR arms = parse_arms(body) { arm :: arms }

parse_arm(body):
  | word = ALNUM binders = parse_arm_binders DARROW body = body
      { { word; word_at = $loc(word); head = ($startpos(word), $endpos(binders));
          binders; body } }

parse_arm_binders:
  | binder = arm_binder { One binder }
  | LPAREN first = arm_binder COMMA second = arm_binder RPAREN
      { Pair (first, second) }

arm_binder:
  | name = ALNUM { node $loc (Some name) }
  | UNDERSCORE { node $loc None }

rules(body):
  | r = rule(body) %prec below_BAR { [ r ] }
  | r = rule(body) BAR rs = rules(body) { r :: rs }

rule(body):
  | pat = pat guard = option(preceded(IF, exp)) DARROW body = body
      { { Ast.pat; guard; body } }

infix_exp:
  | e = infix_over(infix_exp) { e }
  | l = infix_exp EQUALS r = infix_exp { infix $loc Infix.Equal l r }

guard_infix_exp:
  | e = infix_over(guard_infix_exp) { e }

(* The infix chain over [operand], with every operator but `=`. *)
infix_over(operand):
  | e = app_exp { e }
  | l = operand o = INFIX7 r = operand { infix $loc o l r }
  | l = operand STAR r = operand { infix $loc Infix.Times l r }
  | l = operand o = INFIX6 r = operand { infix $loc o l r }
  | l = operand o = INFIXR5 r = operand { infix $loc o l r }
  | l = operand CONS r = operand { infix $loc Infix.Cons l r }
  | l = operand o = INFIX4 r = operand { infix $loc o l r }
  | l = operand o = INFIX3 r = operand { infix $loc o l r }
  | l = operand o = INFIX0 r = operand { infix $loc o l r }

app_exp:
  | e = atomic_exp { e }
  | func = app_exp arg = atomic_exp { node $loc (Ast.Apply { func; arg }) }

atomic_exp:
  | l = literal { node $loc (Ast.Literal l) }
  | n = long_vid
      { match n with
        | Identifier name -> node $loc (Ast.Name name)
        | Op operator -> node $loc (Ast.Operator operator) }
  | HASH l = label { node $loc (Ast.Selector l) }
  | LPAREN RPAREN { node $loc (Ast.Tuple []) }
  | LPAREN e = exp RPAREN { e }
  | LPAREN e = exp COMMA es = separated_nonempty_list(COMMA, exp) RPAREN
      { node $loc (Ast.Tuple (e :: es)) }
  | LPAREN e = exp SEMICOLON es = separated_nonempty_list(SEMICOLON, exp)
    RPAREN
      { node $loc (Ast.Sequence (e :: es)) }
  | LBRACKET es = separated_list(COMMA, exp) RBRACKET
      { node $loc (Ast.List es) }
  | LBRACE fs = separated_list(COMMA, exp_field) RBRACE
      { node $loc (Ast.Record fs) }
  | LBITS segments = separated_list(COMMA, segment) RBITS
      { node $loc (Ast.Bits segments) }
  | LET decs = let_decs IN body = let_body END
      { let_scope (Span.of_lexing $loc) decs body }
  | REGION region = ALNUM word = ALNUM limit = exp IN body = let_body END
      { if word <> "limit" then
          refuse $loc(word) (Grammar_refusal.Region_limit_word word);
        node $loc (Ast.Region { region; limit; body }) }

(* Bit syntax: the segments of a bit pattern and of a builder *)

segment:
  | term = bit_term COLON format = bit_format { { Ast.term; format } }

bit_term:
  | name = ALNUM { node $loc (Ast.Term_name name) }
  | UNDERSCORE { node $loc Ast.Term_skip }
  | magnitude = NAT
      { node $loc
          (Ast.Term_literal (Integer_term { negative = false; magnitude })) }
  | l = LITERAL
      { let literal term = node $loc (Ast.Term_literal term) in
        match l with
        | Ast.Int { negative; magnitude } ->
            literal (Integer_term { negative; magnitude })
        | Word w -> literal (Word_term w)
        | Real r -> literal (Real_term r)
        | Char c -> literal (Char_term c)
        | String _ -> node $loc Ast.Term_string }
  | operator = INFIX6 name = ALNUM
      { if operator <> Infix.Concat then
          refuse $loc(operator) (Grammar_refusal.Bit_pin_operator operator);
        node $loc (Ast.Term_pin name) }
  | LPAREN e = exp RPAREN { node $loc (Ast.Term_expression e) }

bit_format:
  | word = ALNUM { bit_format $loc word None }
  | word = ALNUM LPAREN size = size RPAREN
      { bit_format $loc word (Some (size, None)) }
  | word = ALNUM LPAREN size = size bound = ALNUM max = size_atom RPAREN
      { let format = bit_format $loc word (Some (size, Some max)) in
        if bound <> "max" then
          refuse $loc(bound)
            (Grammar_refusal.Bit_max_word { run = word; word = bound });
        format }

size:
  | s = size_atom { s }
  | l = size o = INFIX7 r = size { size_operation $loc o l r }
  | l = size STAR r = size { size_operation $loc Infix.Times l r }
  | l = size o = INFIX6 r = size { size_operation $loc o l r }

size_atom:
  | name = ALNUM { node $loc (Ast.Size_name name) }
  | magnitude = NAT
      { node $loc (Ast.Size_literal { negative = false; magnitude }) }
  | l = LITERAL
      { match l with
        | Ast.Int { negative; magnitude } ->
            node $loc (Ast.Size_literal { negative; magnitude })
        | Word _ | Real _ | Char _ | String _ ->
            refuse $loc Grammar_refusal.Bit_size_literal }
  | LPAREN s = size RPAREN { s }

exp_field:
  | label = label EQUALS value = exp { { Ast.label; value } }

let_body:
  | e = exp { e }
  | e = exp SEMICOLON es = separated_nonempty_list(SEMICOLON, exp)
      { node $loc (Ast.Sequence (e :: es)) }

(* Declarations *)

decs:
  | (* none *) { [] }
  | d = dec ds = decs { d :: ds }
  | SEMICOLON ds = decs { ds }
  | misplaced_val_star ds = decs { ds }

let_decs:
  | (* none *) { [] }
  | d = dec ds = let_decs { Dec d :: ds }
  | SEMICOLON ds = let_decs { ds }
  | star = val_star ds = let_decs { Star star :: ds }

(* `val* p = e` with one binding: `and` and `rec` are refused, since
   consecutive `val*` declarations say the same. *)
val_star:
  | VAL_STAR binding = val_binding { node $loc binding }
  | VAL_STAR val_binding AND { refuse $loc($3) Grammar_refusal.Val_star_and }
  | VAL_STAR REC { refuse $loc($2) Grammar_refusal.Val_star_rec }

(* A `val*` where SMLMicro does not place it, refused once it is read. *)
misplaced_val_star:
  | val_star { refuse $loc Grammar_refusal.Val_star_outside_let }

dec:
  | VAL tyvars = tyvars bindings = val_bindings
      { node $loc (Ast.Val { tyvars; recursive = false; bindings }) }
  | VAL tyvars = tyvars REC bindings = val_bindings
      { node $loc (Ast.Val { tyvars; recursive = true; bindings }) }
  | annotations = annotations FUN tyvars = tyvars
    functions = separated_nonempty_list(AND, clauses)
      { (* $symbolstartpos: with no annotation, the span starts at `fun`. *)
        node ($symbolstartpos, $endpos)
          (Ast.Fun { annotations; tyvars; functions }) }
  | TYPE bindings = separated_nonempty_list(AND, type_binding)
      { node $loc (Ast.Type bindings) }
  | DATATYPE datatypes = separated_nonempty_list(AND, datatype_binding)
      { node $loc (Ast.Datatype { datatypes; withtypes = [] }) }
  | DATATYPE datatypes = separated_nonempty_list(AND, datatype_binding)
    WITHTYPE withtypes = separated_nonempty_list(AND, type_binding)
      { node $loc (Ast.Datatype { datatypes; withtypes }) }
  | DATATYPE replication = datatype_replication
      { node $loc (Ast.Datatype_replication replication) }
  | LOCAL hidden = decs IN visible = decs END
      { node $loc (Ast.Local { hidden; visible }) }
  | STRUCTURE bindings = separated_nonempty_list(AND, structure_binding)
      { node $loc (Ast.Structure bindings) }
  | OPEN paths = nonempty_list(structure_path)
      { node $loc (Ast.Open paths) }

structure_binding:
  | structure_name = ALNUM ascription = option(ascription)
    EQUALS body = structure_expression
      { node $loc { Ast.structure_name; ascription; structure_body = body } }

ascription:
  | COLON signature = signature_expression { (Ast.Transparent, signature) }
  | SEAL signature = signature_expression { (Ast.Opaque, signature) }

(* Signatures.  A signature is declared only at the top level, as in
   SML, so the grammar reads one only among a program's declarations. *)
signature_dec:
  | SIGNATURE bindings = separated_nonempty_list(AND, signature_binding)
      { node $loc (Ast.Signature bindings) }

signature_binding:
  | signature_name = ALNUM EQUALS body = signature_expression
      { node $loc { Ast.signature_name; signature_body = body } }

signature_expression:
  | SIG specs = specifications END { node $loc (Ast.Sig specs) }
  | name = ALNUM { node $loc (Ast.Signature_name name) }

specifications:
  | (* none *) { [] }
  | s = specification ss = specifications { s @ ss }
  | SEMICOLON ss = specifications { ss }

(* [val x : t and y : u] is two value specifications; a [type] group
   stays one, since its bindings do not see each other. *)
specification:
  | VAL values = separated_nonempty_list(AND, value_specification)
      { values }
  | TYPE types = separated_nonempty_list(AND, type_specification)
      { [ node $loc (Ast.Type_spec types) ] }
  | EQTYPE types = separated_nonempty_list(AND, equality_type_specification)
      { [ node $loc (Ast.Type_spec types) ] }
  | DATATYPE datatypes = separated_nonempty_list(AND, datatype_binding)
      { [ node $loc (Ast.Datatype_spec datatypes) ] }
  | DATATYPE replication = datatype_replication
      { [ node $loc (Ast.Datatype_replication_spec replication) ] }
  | STRUCTURE structures = separated_nonempty_list(AND, structure_specification)
      { structures }
  | INCLUDE SIG specs = specifications END
      { [ node $loc (Ast.Include_spec (node ($startpos($2), $endpos) (Ast.Sig specs))) ] }
  | INCLUDE names = nonempty_list(included_name) { names }

structure_specification:
  | spec_structure = ALNUM COLON spec_signature = signature_expression
      { node $loc (Ast.Structure_spec { spec_structure; spec_signature }) }

(* [include S T] is [include S include T], as in SML. *)
included_name:
  | name = ALNUM
      { node $loc (Ast.Include_spec (node $loc (Ast.Signature_name name))) }

value_specification:
  | value_name = ALNUM COLON value_ty = ty
      { node $loc (Ast.Val_spec { value_name; value_ty }) }

type_specification:
  | spec_params = tyvars spec_name = ALNUM
    definition = option(preceded(EQUALS, ty))
      { let spec_definition =
          match definition with
          | Some ty -> Ast.Manifest ty
          | None -> Ast.Abstract { admits_equality = false }
        in
        node ($symbolstartpos, $endpos)
          { Ast.spec_params; spec_name; spec_definition } }

equality_type_specification:
  | spec_params = tyvars spec_name = ALNUM
      { node ($symbolstartpos, $endpos)
          { Ast.spec_params; spec_name;
            spec_definition = Ast.Abstract { admits_equality = true } } }

structure_expression:
  | STRUCT decs = decs END { Ast.Struct decs }
  | path = structure_path { Ast.Alias path.desc }

(* A structure name, plain or qualified: `A.B` is one LONG_ALNUM token. *)
structure_path:
  | name = ALNUM { node $loc [ name ] }
  | name = LONG_ALNUM { node $loc (name.qualifiers @ [ name.name ]) }

(* An annotation marks the `fun` it stands before.  Anywhere else the
   grammar has no place for it, and Parse reports it as misplaced. *)
%inline annotations:
  | (* none *) { [] }
  | annotations = nonempty_list(annotation) { annotations }

annotation:
  | a = ANNOTATION { node $loc a }

val_bindings:
  | b = val_binding { [ b ] }
  | b = val_binding AND bs = val_bindings { b :: bs }
  | val_binding AND REC
      { refuse $loc($3) Grammar_refusal.Val_and_rec }

val_binding:
  | pattern = pat EQUALS definition = exp { { Ast.pattern; definition } }

clauses:
  | c = clause { [ c ] }
  | c = clause BAR cs = clauses { c :: cs }

(* An infix-form clause would define its operator; it is refused at the
   operator.  `=` is left out of it, so that `fun f = e` stays a syntax
   error at the `=`, the missing parameter it most likely is. *)
clause:
  | fun_name = vid params = nonempty_list(atomic_pat)
    result_ty = option(preceded(COLON, ty))
    clause_guard = option(preceded(IF, guard_exp)) EQUALS clause_body = exp
      { let fun_name = binder $loc(fun_name) fun_name in
        (match clause_guard with
        | Some _
          when leading_equality (Span.of_lexing $loc(clause_body)).start
                 clause_body ->
            refuse $loc(clause_guard) Grammar_refusal.Guard_equality
        | Some _ | None -> ());
        node $loc
          { Ast.fun_name; params; result_ty; clause_guard; clause_body } }
  | atomic_pat o = clause_operator
      { refuse $loc(o) (Grammar_refusal.Infix_clause o) }
  | LPAREN atomic_pat o = clause_operator
      { refuse $loc(o) (Grammar_refusal.Infix_clause o) }

(* Every infix identifier: [clause_operator] and `=`. *)
operator:
  | o = clause_operator { o }
  | EQUALS { Infix.Equal }

clause_operator:
  | o = INFIX7 { o }
  | STAR { Infix.Times }
  | o = INFIX6 { o }
  | o = INFIXR5 { o }
  | CONS { Infix.Cons }
  | o = INFIX4 { o }
  | o = INFIX3 { o }
  | o = INFIX0 { o }

type_binding:
  | type_params = tyvars type_name = ALNUM EQUALS abbreviation = ty
      { node $loc { Ast.type_params; type_name; abbreviation } }

datatype_binding:
  | datatype_params = tyvars datatype_name = ALNUM EQUALS
    constructors = separated_nonempty_list(BAR, constructor_binding)
      { (* $symbolstartpos: with no parameters, the span starts at the
           name. *)
        node ($symbolstartpos, $endpos)
          { Ast.datatype_params; datatype_name; constructors } }

(* The parameters are the original's, so none is written. *)
datatype_replication:
  | parameters = tyvars replica = ALNUM EQUALS DATATYPE original = long_tycon
      { if not (List.is_empty parameters) then
          refuse $loc(parameters) Grammar_refusal.Replication_parameters;
        { Ast.replica; original = node $loc(original) original } }

constructor_binding:
  | constructor_name = constructor_name argument = option(preceded(OF, ty))
      { node $loc { Ast.constructor_name; argument } }

(* A datatype declares no infix constructor, so `op` before one is
   refused, and so is a constructor spelled as an infix identifier. *)
constructor_name:
  | x = ALNUM { x }
  | x = SYMBOLIC { x }
  | OP { refuse $loc Grammar_refusal.Constructor_op }
  | o = operator { refuse $loc (Grammar_refusal.Rebound_infix o) }
