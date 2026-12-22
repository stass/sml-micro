(* Nesting: finds the first node of a tree nested deeper than a limit.

   A node's depth is one more than the depth of the node it stands in; the
   declarations of the program stand at depth 1.  The walk visits every
   node in source order and stops at the first one deeper than the limit,
   by the module's one exception, [Too_deep], caught in [beyond]; so its
   recursion is never deeper than the limit.  A node's children are listed
   by one function per kind of node.

   Entry point: [beyond].  Caller: Parse. *)

exception Too_deep of Span.t

type cx = { limit : int }

let enter cx depth (node : _ Ast.node) =
  if depth > cx.limit then raise (Too_deep node.span)

let option_iter visit = function None -> () | Some value -> visit value

let rec ty cx depth (t : Ast.ty) =
  enter cx depth t;
  let inner = ty cx (depth + 1) in
  match t.desc with
  | Ty_var _ -> ()
  | Ty_con { args; con = _ } -> List.iter inner args
  | Ty_tuple ts -> List.iter inner ts
  | Ty_record fields ->
      List.iter (fun (field : _ Ast.field) -> inner field.value) fields
  | Ty_arrow { domain; range } ->
      inner domain;
      inner range
  | Ty_local marked -> inner marked

let rec size cx depth (s : Ast.size) =
  enter cx depth s;
  match s.desc with
  | Size_literal _ | Size_name _ -> ()
  | Size_operation { operator = _; left; right } ->
      size cx (depth + 1) left;
      size cx (depth + 1) right

(* A segment's term and format stand one deeper than the binary, and its
   sizes one deeper than the format. *)
let segment cx depth expression (s : _ Ast.segment) =
  enter cx depth s.term;
  (match s.term.desc with
   | Term_expression e -> expression e
   | Term_name _ | Term_skip | Term_literal _ | Term_pin _ | Term_string -> ());
  enter cx depth s.format;
  match s.format.desc with
  | Integer_format _ -> ()
  | Run_format { run = _; size = sized; max } ->
      option_iter (size cx (depth + 1)) sized;
      option_iter (size cx (depth + 1)) max

let rec pat cx depth (p : Ast.pat) =
  enter cx depth p;
  let inner = pat cx (depth + 1) in
  match p.desc with
  | Pat_wildcard | Pat_literal _ | Pat_name _ -> ()
  | Pat_con { con = _; arg } | Pat_op_con { operator = _; arg } ->
      inner arg
  | Pat_cons { head; tail } ->
      inner head;
      inner tail
  | Pat_tuple ps | Pat_list ps -> List.iter inner ps
  | Pat_record { fields; flexible = _ } ->
      List.iter (fun (field : _ Ast.field) -> inner field.value) fields
  | Pat_constraint { pat = constrained; ty = t } ->
      inner constrained;
      ty cx (depth + 1) t
  | Pat_as { alias = _; pat = layered } -> inner layered
  | Pat_bits segs -> List.iter (segment cx (depth + 1) ignore) segs

let type_binding cx depth (binding : Ast.type_binding Ast.node) =
  enter cx depth binding;
  let { Ast.type_params = _; type_name = _; abbreviation } = binding.desc in
  ty cx (depth + 1) abbreviation

let datatype_binding cx depth (binding : Ast.datatype_binding Ast.node) =
  enter cx depth binding;
  let constructor (c : Ast.constructor_binding Ast.node) =
    enter cx (depth + 1) c;
    let { Ast.constructor_name = _; argument } = c.desc in
    option_iter (ty cx (depth + 2)) argument
  in
  let { Ast.datatype_params = _; datatype_name = _; constructors } =
    binding.desc
  in
  List.iter constructor constructors

let rec specification cx depth (spec : Ast.specification Ast.node) =
  enter cx depth spec;
  match spec.desc with
  | Val_spec { value_name = _; value_ty } -> ty cx (depth + 1) value_ty
  | Type_spec types ->
      List.iter
        (fun (t : Ast.type_specification Ast.node) ->
          enter cx (depth + 1) t;
          match t.desc.spec_definition with
          | Manifest definition -> ty cx (depth + 2) definition
          | Abstract _ -> ())
        types
  | Datatype_spec datatypes ->
      List.iter (datatype_binding cx (depth + 1)) datatypes
  | Datatype_replication_spec { replica = _; original } ->
      enter cx (depth + 1) original
  | Structure_spec { spec_structure = _; spec_signature } ->
      signature_expression cx (depth + 1) spec_signature
  | Include_spec signature -> signature_expression cx (depth + 1) signature

and signature_expression cx depth
    (signature : Ast.signature_expression Ast.node) =
  enter cx depth signature;
  match signature.desc with
  | Sig specs -> List.iter (specification cx (depth + 1)) specs
  | Signature_name _ -> ()

let rec exp cx depth (e : Ast.exp) =
  enter cx depth e;
  let inner = exp cx (depth + 1) in
  let rule (r : Ast.rule) =
    pat cx (depth + 1) r.pat;
    Option.iter inner r.guard;
    inner r.body
  in
  match e.desc with
  | Literal _ | Name _ | Operator _ | Selector _ -> ()
  | Tuple es | Sequence es | List es -> List.iter inner es
  | Record fields ->
      List.iter (fun (field : _ Ast.field) -> inner field.value) fields
  | Let { decs; body } ->
      List.iter (dec cx (depth + 1)) decs;
      inner body
  | Val_star { pattern; definition; rest } ->
      pat cx (depth + 1) pattern;
      inner definition;
      inner rest
  | Apply { func; arg } ->
      inner func;
      inner arg
  | Infix { operator = _; left; right }
  | Andalso { left; right }
  | Orelse { left; right } ->
      inner left;
      inner right
  | Constraint { exp = constrained; ty = t } ->
      inner constrained;
      ty cx (depth + 1) t
  | If { condition; consequent; alternative } ->
      inner condition;
      inner consequent;
      inner alternative
  | While { condition; body } ->
      inner condition;
      inner body
  | Case { subject; rules } ->
      inner subject;
      List.iter rule rules
  | Fn rules -> List.iter rule rules
  | Region { limit; body; _ } ->
      inner limit;
      inner body
  | At { exp = placed; _ } -> inner placed
  | Bits segs -> List.iter (segment cx (depth + 1) (exp cx (depth + 2))) segs
  | Parse { subject; layout; on_done; on_need; on_bad; _ } ->
      inner subject;
      enter cx (depth + 1) layout;
      List.iter (segment cx (depth + 2) ignore) layout.desc;
      inner on_done;
      inner on_need;
      inner on_bad

and dec cx depth (d : Ast.dec) =
  enter cx depth d;
  let inner = dec cx (depth + 1) in
  match d.desc with
  | Val { tyvars = _; recursive = _; bindings } ->
      List.iter (val_binding cx (depth + 1)) bindings
  | Fun { annotations = _; tyvars = _; functions } ->
      List.iter (List.iter (clause cx (depth + 1))) functions
  | Type bindings -> List.iter (type_binding cx (depth + 1)) bindings
  | Datatype { datatypes; withtypes } ->
      List.iter (datatype_binding cx (depth + 1)) datatypes;
      List.iter (type_binding cx (depth + 1)) withtypes
  | Datatype_replication { replica = _; original } ->
      enter cx (depth + 1) original
  | Local { hidden; visible } ->
      List.iter inner hidden;
      List.iter inner visible
  | Structure bindings ->
      List.iter
        (fun (binding : Ast.structure_binding Ast.node) ->
          option_iter
            (fun (_, signature) ->
              signature_expression cx (depth + 1) signature)
            binding.desc.ascription;
          match binding.desc.structure_body with
          | Struct decs -> List.iter inner decs
          | Alias _ -> ())
        bindings
  | Signature bindings ->
      List.iter
        (fun (binding : Ast.signature_binding Ast.node) ->
          signature_expression cx (depth + 1) binding.desc.signature_body)
        bindings
  | Open _ -> ()

and val_binding cx depth ({ pattern; definition } : Ast.val_binding) =
  pat cx depth pattern;
  exp cx depth definition

and clause cx depth (c : Ast.clause Ast.node) =
  enter cx depth c;
  let { Ast.fun_name = _; params; result_ty; clause_guard; clause_body } =
    c.desc
  in
  List.iter (pat cx (depth + 1)) params;
  option_iter (ty cx (depth + 1)) result_ty;
  option_iter (exp cx (depth + 1)) clause_guard;
  exp cx (depth + 1) clause_body

let beyond ~limit program =
  let cx = { limit } in
  match List.iter (dec cx 1) program with
  | () -> None
  | exception Too_deep span -> Some span
