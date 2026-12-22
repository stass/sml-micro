(* Strip: a syntax tree with every span replaced by one fixed span, so that
   two trees compare equal exactly when they differ in spans alone.  The
   round-trip tests compare stripped trees with structural equality.

   Entry point: [program].  Callers: test_syntax, fuzz_syntax. *)

let origin = { Span.line = 0; column = 0 }

let no_span =
  { Span.file = Source_text.path ""; start = origin; stop = origin }

let node desc : _ Ast.node = { desc; span = no_span }

let field strip ({ label; value } : _ Ast.field) : _ Ast.field =
  { label; value = strip value }

let rec ty (t : Ast.ty) : Ast.ty =
  node
    (match t.desc with
     | Ty_var _ as var -> var
     | Ty_con { args; con } -> Ty_con { args = List.map ty args; con }
     | Ty_tuple ts -> Ty_tuple (List.map ty ts)
     | Ty_record fields -> Ty_record (List.map (field ty) fields)
     | Ty_arrow { domain; range } ->
         Ty_arrow { domain = ty domain; range = ty range }
     | Ty_local marked -> Ty_local (ty marked)
      : Ast.ty_desc)

let rec size (s : Ast.size) : Ast.size =
  node
    (match s.desc with
     | (Size_literal _ | Size_name _) as leaf -> leaf
     | Size_operation { operator; left; right } ->
         Size_operation { operator; left = size left; right = size right }
      : Ast.size_desc)

let format (f : Ast.format Ast.node) : Ast.format Ast.node =
  node
    (match f.desc with
     | Integer_format _ as integer -> integer
     | Run_format { run; size = sized; max } ->
         Run_format
           { run; size = Option.map size sized; max = Option.map size max })

(* [segment expression s] strips [s], the expression of a parenthesized
   term by [expression]. *)
let segment expression (s : _ Ast.segment) : _ Ast.segment =
  let term : _ Ast.term =
    match s.term.desc with
    | Term_name name -> Term_name name
    | Term_skip -> Term_skip
    | Term_literal literal -> Term_literal literal
    | Term_pin name -> Term_pin name
    | Term_expression e -> Term_expression (expression e)
    | Term_string -> Term_string
  in
  { term = node term; format = format s.format }

let rec pat (p : Ast.pat) : Ast.pat =
  node
    (match p.desc with
     | (Pat_wildcard | Pat_literal _ | Pat_name _) as leaf -> leaf
     | Pat_con { con; arg } -> Pat_con { con; arg = pat arg }
     | Pat_op_con { operator; arg } ->
         Pat_op_con { operator; arg = pat arg }
     | Pat_cons { head; tail } -> Pat_cons { head = pat head; tail = pat tail }
     | Pat_tuple ps -> Pat_tuple (List.map pat ps)
     | Pat_list ps -> Pat_list (List.map pat ps)
     | Pat_record { fields; flexible } ->
         Pat_record { fields = List.map (field pat) fields; flexible }
     | Pat_constraint { pat = p; ty = t } ->
         Pat_constraint { pat = pat p; ty = ty t }
     | Pat_as { alias; pat = p } -> Pat_as { alias; pat = pat p }
     | Pat_bits segments -> Pat_bits (List.map (segment Fun.id) segments)
      : Ast.pat_desc)

let type_binding (binding : Ast.type_binding Ast.node) =
  node { binding.desc with abbreviation = ty binding.desc.abbreviation }

let constructor (c : Ast.constructor_binding Ast.node) =
  node { c.desc with argument = Option.map ty c.desc.argument }

let datatype_binding (binding : Ast.datatype_binding Ast.node) =
  node
    { binding.desc with
      constructors = List.map constructor binding.desc.constructors }

let datatype_replication { Ast.replica; original } =
  { Ast.replica; original = node original.desc }

let rec exp (e : Ast.exp) : Ast.exp =
  node
    (match e.desc with
     | (Literal _ | Name _ | Operator _ | Selector _) as leaf -> leaf
     | Tuple es -> Tuple (List.map exp es)
     | Sequence es -> Sequence (List.map exp es)
     | List es -> List (List.map exp es)
     | Record fields -> Record (List.map (field exp) fields)
     | Let { decs; body } -> Let { decs = List.map dec decs; body = exp body }
     | Val_star { pattern; definition; rest } ->
         Val_star
           { pattern = pat pattern;
             definition = exp definition;
             rest = exp rest }
     | Apply { func; arg } -> Apply { func = exp func; arg = exp arg }
     | Infix { operator; left; right } ->
         Infix { operator; left = exp left; right = exp right }
     | Constraint { exp = e; ty = t } -> Constraint { exp = exp e; ty = ty t }
     | Andalso { left; right } -> Andalso { left = exp left; right = exp right }
     | Orelse { left; right } -> Orelse { left = exp left; right = exp right }
     | If { condition; consequent; alternative } ->
         If
           { condition = exp condition;
             consequent = exp consequent;
             alternative = exp alternative }
     | While { condition; body } ->
         While { condition = exp condition; body = exp body }
     | Case { subject; rules } ->
         Case { subject = exp subject; rules = List.map rule rules }
     | Fn rules -> Fn (List.map rule rules)
     | Region { region; limit; body } ->
         Region { region; limit = exp limit; body = exp body }
     | At { exp = e; region } -> At { exp = exp e; region }
     | Bits segments -> Bits (List.map (segment exp) segments)
     | Parse
         { subject; layout; used; on_done; need; on_need; reason; offset;
           on_bad } ->
         Parse
           { subject = exp subject;
             layout = node (List.map (segment Fun.id) layout.desc);
             used = node used.desc;
             on_done = exp on_done;
             need = node need.desc;
             on_need = exp on_need;
             reason = node reason.desc;
             offset = node offset.desc;
             on_bad = exp on_bad }
      : Ast.exp_desc)

and rule ({ pat = p; guard; body } : Ast.rule) : Ast.rule =
  { pat = pat p; guard = Option.map exp guard; body = exp body }

and dec (d : Ast.dec) : Ast.dec =
  node
    (match d.desc with
     | Val { tyvars; recursive; bindings } ->
         Val { tyvars; recursive; bindings = List.map val_binding bindings }
     | Fun { annotations; tyvars; functions } ->
         Fun
           { annotations =
               List.map (fun (a : _ Ast.node) -> node a.desc) annotations;
             tyvars;
             functions = List.map (List.map clause) functions }
     | Type bindings -> Type (List.map type_binding bindings)
     | Datatype_replication replication ->
         Datatype_replication (datatype_replication replication)
     | Datatype { datatypes; withtypes } ->
         Datatype
           { datatypes = List.map datatype_binding datatypes;
             withtypes = List.map type_binding withtypes }
     | Local { hidden; visible } ->
         Local { hidden = List.map dec hidden; visible = List.map dec visible }
     | Structure bindings ->
         Structure
           (List.map
              (fun (b : Ast.structure_binding Ast.node) ->
                node
                  { b.desc with
                    ascription =
                      Option.map
                        (fun (kind, s) -> (kind, signature s))
                        b.desc.ascription;
                    structure_body =
                      (match b.desc.structure_body with
                       | Struct decs -> Struct (List.map dec decs)
                       | Alias _ as alias -> alias) })
              bindings)
     | Open paths -> Open (List.map (fun (p : _ Ast.node) -> node p.desc) paths)
     | Signature bindings ->
         Signature
           (List.map
              (fun (b : Ast.signature_binding Ast.node) ->
                node
                  { b.desc with signature_body = signature b.desc.signature_body })
              bindings)
      : Ast.dec_desc)

and signature (s : Ast.signature_expression Ast.node) =
  node
    (match s.desc with
     | Sig specs -> Sig (List.map specification specs)
     | Signature_name _ as name -> name
      : Ast.signature_expression)

and specification (s : Ast.specification Ast.node) =
  node
    (match s.desc with
     | Val_spec { value_name; value_ty } ->
         Val_spec { value_name; value_ty = ty value_ty }
     | Type_spec types ->
         Type_spec
           (List.map
              (fun (t : Ast.type_specification Ast.node) ->
                node
                  { t.desc with
                    spec_definition =
                      (match t.desc.spec_definition with
                      | Manifest definition -> Manifest (ty definition)
                      | Abstract _ as abstract -> abstract);
                  })
              types)
     | Datatype_replication_spec replication ->
         Datatype_replication_spec (datatype_replication replication)
     | Datatype_spec datatypes ->
         Datatype_spec (List.map datatype_binding datatypes)
     | Structure_spec { spec_structure; spec_signature } ->
         Structure_spec
           { spec_structure; spec_signature = signature spec_signature }
     | Include_spec included -> Include_spec (signature included)
      : Ast.specification)

and val_binding ({ pattern; definition } : Ast.val_binding) : Ast.val_binding
    =
  { pattern = pat pattern; definition = exp definition }

and clause (c : Ast.clause Ast.node) =
  let { Ast.fun_name; params; result_ty; clause_guard; clause_body } =
    c.desc
  in
  node
    { Ast.fun_name;
      params = List.map pat params;
      result_ty = Option.map ty result_ty;
      clause_guard = Option.map exp clause_guard;
      clause_body = exp clause_body }

let program declarations = List.map dec declarations
