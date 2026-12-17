(* Decide: one walk over a closed top-level declaration's tree that
   rebuilds it with every decision made.  Each node keeps its type and
   span; only the decided parts change. *)

open Typed_tree

let rec exp (node : Primitive.reference exp_of) : Typed_tree.exp =
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Literal literal -> Literal literal
    | Var var -> Var var
    | Con con -> Con con
    | Operation reference -> Operation (Primitive.resolve reference node.ty)
    | Tuple parts -> Tuple (List.map exp parts)
    | Select { label; record } -> Select { label; record = exp record }
    | Record fields -> Record (List.map field fields)
    | Sequence parts -> Sequence (List.map exp parts)
    | List elements -> List (List.map exp elements)
    | Let { decs; body } -> Let { decs = List.map dec decs; body = exp body }
    | Apply { func; arg } -> Apply { func = exp func; arg = exp arg }
    | Andalso { left; right } -> Andalso { left = exp left; right = exp right }
    | Orelse { left; right } -> Orelse { left = exp left; right = exp right }
    | If { condition; consequent; alternative } ->
        If
          {
            condition = exp condition;
            consequent = exp consequent;
            alternative = exp alternative;
          }
    | While { condition; body } ->
        While { condition = exp condition; body = exp body }
    | Case { subject; rules } ->
        Case { subject = exp subject; rules = List.map rule rules }
    | Fn rules -> Fn (List.map rule rules)
  in
  { node with desc }

and field (field : Primitive.reference exp_of Ast.field) :
    Typed_tree.exp Ast.field =
  { field with value = exp field.value }

and rule ({ pat; body } : Primitive.reference rule_of) : Typed_tree.rule =
  { pat; body = exp body }

and dec (node : Primitive.reference dec_of) : Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings -> Val (List.map val_binding bindings)
    | Fun { functions; generalized } ->
        Fun { functions = List.map function_binding functions; generalized }
    | Datatype declarations -> Datatype declarations
    | Local { hidden; visible } ->
        Local { hidden = List.map dec hidden; visible = List.map dec visible }
  in
  { node with desc }

and val_binding ({ pattern; definition; generalized } :
                  Primitive.reference val_binding_of) : Typed_tree.val_binding =
  { pattern; definition = exp definition; generalized }

and function_binding ({ var; function_ty; clauses } :
                       Primitive.reference function_binding_of) :
    Typed_tree.function_binding =
  { var; function_ty; clauses = List.map clause clauses }

and clause (node : Primitive.reference clause_of Ast.node) :
    Typed_tree.clause Ast.node =
  let { params; clause_body } = node.desc in
  { node with desc = { params; clause_body = exp clause_body } }
