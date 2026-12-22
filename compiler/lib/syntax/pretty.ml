(* Pretty: a syntax tree as source text that parses back to it.

   Each construct is written at a level: atomic (literals, names,
   bracketed forms), applied (an application, `t list`, `SOME x`), infixed
   (an infix expression, `::` in a pattern, a tuple type) or any (the
   keyword forms, constraints, layered patterns, arrows).  A place in the
   text admits constructs up to some level, and a construct above it is
   parenthesized.  The places follow the grammar (parser.mly), with two
   choices that keep the printer independent of precedences:

   - an operand of an infix operator admits only the applied level, so
     `a + b * c` is written `a + (b * c)`;
   - a place followed by a token that could continue a construct admits
     only the infixed level: the body of a rule or clause before `|`
     (a `case` there would take the `|`).  Every other place admits any
     level, because what follows it closes the construct: `)`, `then`,
     `in`, the next declaration.

   Literals are written so that the lexer reads back the same value: an
   integer in decimal, text with every byte that is not printable ASCII as
   a decimal escape.  A "(" never stands right before a "*" (which would
   open a comment).

   Entry point: [program].  Callers: tests; diagnostics of later stages. *)

type level = Atomic | Applied | Infixed | Any

let rank = function Atomic -> 0 | Applied -> 1 | Infixed -> 2 | Any -> 3

let parenthesize text =
  if String.starts_with ~prefix:"*" text then "( " ^ text ^ ")"
  else "(" ^ text ^ ")"

let at limit level text =
  if rank level > rank limit then parenthesize text else text

let comma_list texts = String.concat ", " texts

let long_name ({ qualifiers; name } : Ast.long_name) =
  String.concat "." (qualifiers @ [ name ])

(* An operator used as a value, or applied as a constructor in a
   pattern. *)
let written_with_op operator = "op " ^ Infix.spelling operator

let literal : Ast.literal -> string = function
  | Int { negative; magnitude } ->
      (if negative then "~" else "") ^ Printf.sprintf "%Lu" magnitude
  | Word value -> Printf.sprintf "0w%Lu" value
  | Real text -> text
  | Char character -> "#\"" ^ Source_text.escaped_character character ^ "\""
  | String text -> "\"" ^ Source_text.escaped text ^ "\""

(* Bit syntax.  Sizes are written fully parenthesized, so no precedence is
   left to the reader. *)

let rec size (s : Ast.size) =
  match s.desc with
  | Size_literal { negative; magnitude } -> literal (Int { negative; magnitude })
  | Size_name name -> name
  | Size_operation { operator; left; right } ->
      let spelling : Ast.size_operator -> string = function
        | Size_add -> "+"
        | Size_sub -> "-"
        | Size_mul -> "*"
        | Size_div -> "div"
        | Size_mod -> "mod"
      in
      "(" ^ size left ^ " " ^ spelling operator ^ " " ^ size right ^ ")"

let format (f : Ast.format Ast.node) =
  match f.desc with
  | Integer_format { signed; width; endian } ->
      (if signed then "i" else "u")
      ^ string_of_int width
      ^ (match endian with Little_endian -> "le" | Big_endian -> "")
  | Run_format { run; size = sized; max } ->
      let name = match run with Bytes_run -> "bytes" | Bits_run -> "bits" | Pad_run -> "pad" in
      (match sized with
       | None -> name
       | Some s ->
           let bound = match max with None -> "" | Some m -> " max " ^ size m in
           name ^ "(" ^ size s ^ bound ^ ")")

(* [segments expression segs] writes a binary; [expression] writes the
   expression of a parenthesized term. *)
let segments expression (segs : _ Ast.segment list) =
  let term (t : _ Ast.term Ast.node) =
    match t.desc with
    | Term_name name -> name
    | Term_skip -> "_"
    | Term_literal (Integer_term { negative; magnitude }) ->
        literal (Int { negative; magnitude })
    | Term_literal (Word_term w) -> literal (Word w)
    | Term_literal (Real_term r) -> literal (Real r)
    | Term_literal (Char_term c) -> literal (Char c)
    | Term_pin name -> "^" ^ name
    | Term_expression e -> "(" ^ expression e ^ ")"
    | Term_string -> "\"\""
  in
  let segment (s : _ Ast.segment) = term s.term ^ ":" ^ format s.format in
  "<<" ^ String.concat ", " (List.map segment segs) ^ ">>"

let record fields value =
  let field ({ label; value = v } : _ Ast.field) = value label v in
  "{" ^ comma_list (List.map field fields) ^ "}"

(* Types *)

let ty_level (t : Ast.ty) =
  match t.desc with
  | Ty_var _ | Ty_record _ | Ty_con { args = []; con = _ } -> Atomic
  | Ty_con { args = _ :: _; con = _ } -> Applied
  | Ty_tuple _ | Ty_local _ -> Infixed
  | Ty_arrow _ -> Any

let rec ty_at limit t = at limit (ty_level t) (ty t)

and ty (t : Ast.ty) =
  match t.desc with
  | Ty_var name -> "'" ^ name
  | Ty_con { args = []; con } -> long_name con
  | Ty_con { args = [ arg ]; con } -> ty_at Applied arg ^ " " ^ long_name con
  | Ty_con { args = _ :: _ :: _ as args; con } ->
      parenthesize (comma_list (List.map (ty_at Any) args))
      ^ " "
      ^ long_name con
  | Ty_tuple ts -> String.concat " * " (List.map (ty_at Applied) ts)
  | Ty_record fields ->
      record fields (fun label value -> label ^ " : " ^ ty_at Any value)
  | Ty_arrow { domain; range } ->
      ty_at Infixed domain ^ " -> " ^ ty_at Any range
  | Ty_local marked -> "local " ^ ty_at Applied marked

(* Patterns *)

let pat_level (p : Ast.pat) =
  match p.desc with
  | Pat_wildcard | Pat_literal _ | Pat_name _ | Pat_tuple _ | Pat_list _
  | Pat_record _ | Pat_bits _ ->
      Atomic
  | Pat_con _ | Pat_op_con _ -> Applied
  | Pat_cons _ -> Infixed
  | Pat_constraint _ | Pat_as _ -> Any

let rec pat_at limit p = at limit (pat_level p) (pat p)

and pat (p : Ast.pat) =
  match p.desc with
  | Pat_wildcard -> "_"
  | Pat_literal l -> literal l
  | Pat_name name -> long_name name
  | Pat_con { con; arg } -> long_name con ^ " " ^ pat_at Atomic arg
  | Pat_op_con { operator; arg } ->
      written_with_op operator ^ " " ^ pat_at Atomic arg
  | Pat_cons { head; tail } ->
      pat_at Applied head ^ " :: " ^ pat_at Infixed tail
  | Pat_tuple ps -> parenthesize (comma_list (List.map (pat_at Any) ps))
  | Pat_list ps -> "[" ^ comma_list (List.map (pat_at Any) ps) ^ "]"
  | Pat_record { fields; flexible } -> pat_record fields ~flexible
  | Pat_constraint { pat = constrained; ty = t } ->
      pat_at Infixed constrained ^ " : " ^ ty_at Any t
  | Pat_as { alias; pat = layered } ->
      alias ^ " as " ^ pat_at Any layered
  | Pat_bits segs -> segments (fun () -> "()") segs

and pat_record fields ~flexible =
  let field ({ label; value } : _ Ast.field) =
    label ^ " = " ^ pat_at Any value
  in
  let rest = if flexible then [ "..." ] else [] in
  "{" ^ comma_list (List.map field fields @ rest) ^ "}"

(* Declarations and expressions *)

let tyvars_prefix = function
  | [] -> ""
  | [ name ] -> "'" ^ name ^ " "
  | names ->
      parenthesize (comma_list (List.map (fun name -> "'" ^ name) names))
      ^ " "

let type_binding (binding : Ast.type_binding Ast.node) =
  let { Ast.type_params; type_name; abbreviation } = binding.desc in
  tyvars_prefix type_params ^ type_name ^ " = " ^ ty_at Any abbreviation

let type_specification (spec : Ast.type_specification Ast.node) =
  let { Ast.spec_params; spec_name; spec_definition } = spec.desc in
  tyvars_prefix spec_params ^ spec_name
  ^
  match spec_definition with
  | Abstract _ -> ""
  | Manifest definition -> " = " ^ ty_at Any definition

let constructor (c : Ast.constructor_binding Ast.node) =
  match c.desc.argument with
  | None -> c.desc.constructor_name
  | Some argument -> c.desc.constructor_name ^ " of " ^ ty_at Any argument

let datatype_replication { Ast.replica; original } =
  "datatype " ^ replica ^ " = datatype " ^ long_name original.desc

let datatype_binding (binding : Ast.datatype_binding Ast.node) =
  let { Ast.datatype_params; datatype_name; constructors } = binding.desc in
  tyvars_prefix datatype_params
  ^ datatype_name
  ^ " = "
  ^ String.concat " | " (List.map constructor constructors)

let rec specification (spec : Ast.specification Ast.node) =
  match spec.desc with
  | Val_spec { value_name; value_ty } ->
      "val " ^ value_name ^ " : " ^ ty_at Any value_ty
  | Type_spec types ->
      let admits_equality (t : Ast.type_specification Ast.node) =
        match t.desc.spec_definition with
        | Abstract { admits_equality } -> admits_equality
        | Manifest _ -> false
      in
      let keyword =
        if List.exists admits_equality types then "eqtype " else "type "
      in
      keyword ^ String.concat " and " (List.map type_specification types)
  | Datatype_spec datatypes ->
      "datatype " ^ String.concat " and " (List.map datatype_binding datatypes)
  | Datatype_replication_spec replication -> datatype_replication replication
  | Structure_spec { spec_structure; spec_signature } ->
      "structure " ^ spec_structure ^ " : "
      ^ signature_expression spec_signature
  | Include_spec signature -> "include " ^ signature_expression signature

and signature_expression (signature : Ast.signature_expression Ast.node) =
  match signature.desc with
  | Sig specs ->
      String.concat " " ([ "sig" ] @ List.map specification specs @ [ "end" ])
  | Signature_name name -> name

let signature_binding (binding : Ast.signature_binding Ast.node) =
  binding.desc.signature_name ^ " = "
  ^ signature_expression binding.desc.signature_body

let exp_level (e : Ast.exp) =
  match e.desc with
  | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
  | List _ | Record _ | Let _ | Val_star _ | Region _ | Bits _ ->
      Atomic
  | Apply _ -> Applied
  | Infix _ -> Infixed
  | Constraint _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
  | At _ | Parse _ ->
      Any

(* [alternatives] writes the elements of a `|` list: each but the last is
   followed by `|`, so its body admits only the infixed level. *)
let alternatives write items =
  let count = List.length items in
  let write_one index item =
    write item ~body_limit:(if index = count - 1 then Any else Infixed)
  in
  String.concat " | " (List.mapi write_one items)

let rec exp_at limit e = at limit (exp_level e) (exp e)

and exp (e : Ast.exp) =
  match e.desc with
  | Literal l -> literal l
  | Name name -> long_name name
  | Operator operator -> written_with_op operator
  | Selector label -> "#" ^ label
  | Tuple es -> parenthesize (comma_list (List.map (exp_at Any) es))
  | Sequence es -> parenthesize (sequence es)
  | List es -> "[" ^ comma_list (List.map (exp_at Any) es) ^ "]"
  | Record fields ->
      record fields (fun label value -> label ^ " = " ^ exp_at Any value)
  | Let { decs; body } -> let_exp (List.map dec decs) body
  | Val_star { pattern; definition; rest } ->
      let_exp [ "val* " ^ val_binding { pattern; definition } ] rest
  | Apply { func; arg } -> exp_at Applied func ^ " " ^ exp_at Atomic arg
  | Infix { operator; left; right } ->
      exp_at Applied left
      ^ " "
      ^ Infix.spelling operator
      ^ " "
      ^ exp_at Applied right
  | Constraint { exp = constrained; ty = t } ->
      exp_at Infixed constrained ^ " : " ^ ty_at Any t
  | Andalso { left; right } ->
      exp_at Infixed left ^ " andalso " ^ exp_at Infixed right
  | Orelse { left; right } ->
      exp_at Infixed left ^ " orelse " ^ exp_at Infixed right
  | If { condition; consequent; alternative } ->
      "if "
      ^ exp_at Any condition
      ^ " then "
      ^ exp_at Any consequent
      ^ " else "
      ^ exp_at Any alternative
  | While { condition; body } ->
      "while " ^ exp_at Any condition ^ " do " ^ exp_at Any body
  | Case { subject; rules } ->
      "case " ^ exp_at Any subject ^ " of " ^ alternatives rule rules
  | Fn rules -> "fn " ^ alternatives rule rules
  | Region { region; limit; body } ->
      String.concat " "
        [ "region"; region; "limit"; exp_at Any limit; "in"; block_body body;
          "end" ]
  | At { exp = placed; region } -> exp_at Infixed placed ^ " at " ^ region
  | Bits segs -> segments (exp_at Any) segs
  | Parse
      { subject; layout; used; on_done; need; on_need; reason; offset; on_bad }
    ->
      (* An arm other than the last is followed by `|`, so its body admits
         only the infixed level, as in [alternatives]. *)
      let binder (b : Ast.arm_binder) =
        match b.desc with Some name -> name | None -> "_"
      in
      let word = Grammar_refusal.arm_word in
      String.concat " "
        [ "parse"; exp_at Any subject; "with";
          segments (fun () -> "()") layout.desc; "of"; word Done_arm;
          binder used; "=>"; exp_at Infixed on_done; "|"; word Need_arm;
          binder need; "=>"; exp_at Infixed on_need; "|"; word Bad_arm;
          "(" ^ binder reason ^ ", " ^ binder offset ^ ")"; "=>";
          exp_at Any on_bad ]

and sequence es = String.concat "; " (List.map (exp_at Any) es)

(* A [let] of the declarations [decs], as text, and [body]. *)
and let_exp decs body =
  String.concat " " ([ "let" ] @ decs @ [ "in"; block_body body; "end" ])

(* The body of a `let` or a `region` block, where a sequence needs no
   parentheses. *)
and block_body body =
  match body.desc with
  | Sequence es -> sequence es
  | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | List _
  | Record _ | Let _ | Val_star _ | Apply _ | Infix _ | Constraint _
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ | Region _ | At _
  | Bits _ | Parse _ ->
      exp_at Any body

and rule (r : Ast.rule) ~body_limit =
  pat_at Any r.pat ^ guard r.guard ^ " => " ^ exp_at body_limit r.body

(* A guard, parenthesized unless atomic: it then ends where the rule's
   `=>` or the clause's `=` stands, whatever its outermost operator. *)
and guard = function None -> "" | Some e -> " if " ^ exp_at Atomic e

and dec (d : Ast.dec) =
  match d.desc with
  | Val { tyvars; recursive; bindings } ->
      "val "
      ^ tyvars_prefix tyvars
      ^ (if recursive then "rec " else "")
      ^ String.concat " and " (List.map val_binding bindings)
  | Fun { annotations; tyvars; functions } ->
      String.concat
        ""
        (List.map
           (fun (a : Annotation.t Ast.node) -> Annotation.spelling a.desc ^ " ")
           annotations)
      ^ "fun "
      ^ tyvars_prefix tyvars
      ^ String.concat " and " (List.map (alternatives clause) functions)
  | Type bindings ->
      "type " ^ String.concat " and " (List.map type_binding bindings)
  | Datatype { datatypes; withtypes } -> datatype datatypes withtypes
  | Datatype_replication replication -> datatype_replication replication
  | Local { hidden; visible } ->
      String.concat
        " "
        ([ "local" ] @ List.map dec hidden @ [ "in" ] @ List.map dec visible
        @ [ "end" ])
  | Structure bindings ->
      "structure "
      ^ String.concat " and " (List.map structure_binding bindings)
  | Signature bindings ->
      "signature "
      ^ String.concat " and " (List.map signature_binding bindings)
  | Open paths ->
      "open "
      ^ String.concat
          " "
          (List.map
             (fun (p : Ast.structure_path Ast.node) -> path p.desc)
             paths)

and path names = String.concat "." names

and structure_binding (binding : Ast.structure_binding Ast.node) =
  binding.desc.structure_name
  ^ (match binding.desc.ascription with
    | None -> ""
    | Some (Transparent, signature) -> " : " ^ signature_expression signature
    | Some (Opaque, signature) -> " :> " ^ signature_expression signature)
  ^ " = "
  ^
  match binding.desc.structure_body with
  | Struct decs ->
      String.concat " " ([ "struct" ] @ List.map dec decs @ [ "end" ])
  | Alias names -> path names

and val_binding (binding : Ast.val_binding) =
  pat_at Any binding.pattern ^ " = " ^ exp_at Any binding.definition

and clause (c : Ast.clause Ast.node) ~body_limit =
  let { Ast.fun_name; params; result_ty; clause_guard; clause_body } =
    c.desc
  in
  let result =
    match result_ty with None -> "" | Some t -> " : " ^ ty_at Any t
  in
  fun_name
  ^ " "
  ^ String.concat " " (List.map (pat_at Atomic) params)
  ^ result
  ^ guard clause_guard
  ^ " = "
  ^ exp_at (clause_body_limit clause_guard ~body_limit) clause_body

(* The body of a guarded clause is parenthesized unless atomic: one that
   opens with an operand of `=` is refused there, as the trace of a guard
   that ended too early. *)
and clause_body_limit clause_guard ~body_limit =
  match clause_guard with None -> body_limit | Some _ -> Atomic

and datatype datatypes withtypes =
  let withtype_text =
    match withtypes with
    | [] -> ""
    | _ :: _ ->
        " withtype " ^ String.concat " and " (List.map type_binding withtypes)
  in
  "datatype "
  ^ String.concat " and " (List.map datatype_binding datatypes)
  ^ withtype_text

let program declarations =
  String.concat "" (List.map (fun d -> dec d ^ "\n") declarations)
