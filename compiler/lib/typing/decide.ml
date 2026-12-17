(* Decide: one walk over a top-level declaration's tree, after its
   overloads have settled, that rebuilds it with every decision made.
   Each node keeps its type and span; only the decided parts change.  The
   first literal its type refuses stops the walk ([Refused], caught by
   [dec] alone). *)

open Typed_tree

type pending_exp = (Primitive.reference, Ast.literal) exp_of

exception Refused of Type_error.t

let refuse span problem = raise (Refused { Type_error.span; problem })

(* A number literal's type: Infer gave it an overloaded variable the
   settled overloads have fixed to a type its use admits. *)
let integer_type span ty =
  match Types.view ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Integer integer -> integer
      | Float _ | Bool | Char | String | List | Option | Result | Ref ->
          Internal_error.at span "an integer literal not of an integer type")
  | Constructed { tycon = Datatype _; _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at span "an integer literal not of an integer type"

let float_format span ty =
  match Types.view ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Float format -> format
      | Integer _ | Bool | Char | String | List | Option | Result | Ref ->
          Internal_error.at span "a float literal not of a float type")
  | Constructed { tycon = Datatype _; _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at span "a float literal not of a float type"

(* An integer or word literal must fit its type (design 4); a float
   literal must round to a finite value in its format.  Each is converted
   here once, for every later stage. *)
let integer_value span ty ~negative magnitude =
  let at = integer_type span ty in
  let { Types.negative_limit; positive_limit } = Types.integer_range at in
  let limit = if negative then negative_limit else positive_limit in
  if Int64.unsigned_compare magnitude limit > 0 then
    refuse span (Literal_out_of_range at);
  let unsigned = Exact.of_unsigned_int64 magnitude in
  let value = if negative then Exact.negate unsigned else unsigned in
  Integer_value { at; value }

let literal span ty : Ast.literal -> literal = function
  | Int { negative; magnitude } -> integer_value span ty ~negative magnitude
  | Word magnitude -> integer_value span ty ~negative:false magnitude
  | Real text -> (
      let format = float_format span ty in
      match Float_literal.round format text with
      | Some pattern -> Float_value pattern
      | None -> refuse span (Float_literal_infinite format))
  | Char character -> Char_value character
  | String text -> String_value text

let rec pat (node : Ast.literal pat_of) : Typed_tree.pat =
  let desc : Typed_tree.pat_desc =
    match node.desc with
    | Pat_wildcard -> Pat_wildcard
    | Pat_literal written -> Pat_literal (literal node.span node.ty written)
    | Pat_bind var -> Pat_bind var
    | Pat_con { con; arg } -> Pat_con { con; arg = Option.map pat arg }
    | Pat_tuple parts -> Pat_tuple (List.map pat parts)
    | Pat_record fields ->
        Pat_record
          (List.map
             (fun (field : _ Ast.field) ->
               { field with value = pat field.value })
             fields)
    | Pat_list elements -> Pat_list (List.map pat elements)
    | Pat_as { var; pat = inner } -> Pat_as { var; pat = pat inner }
  in
  { node with desc }

let rec exp (node : pending_exp) : Typed_tree.exp =
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Literal written -> Literal (literal node.span node.ty written)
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

and field (field : pending_exp Ast.field) : Typed_tree.exp Ast.field =
  { field with value = exp field.value }

and rule ({ pat = written; body } : (Primitive.reference, Ast.literal) rule_of)
    : Typed_tree.rule =
  { pat = pat written; body = exp body }

and dec (node : (Primitive.reference, Ast.literal) dec_of) : Typed_tree.dec =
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

and val_binding
    ({ pattern; definition; generalized } :
      (Primitive.reference, Ast.literal) val_binding_of) :
    Typed_tree.val_binding =
  { pattern = pat pattern; definition = exp definition; generalized }

and function_binding
    ({ var; function_ty; clauses } :
      (Primitive.reference, Ast.literal) function_binding_of) :
    Typed_tree.function_binding =
  { var; function_ty; clauses = List.map clause clauses }

and clause (node : (Primitive.reference, Ast.literal) clause_of Ast.node) :
    Typed_tree.clause Ast.node =
  let { params; clause_body } = node.desc in
  {
    node with
    desc = { params = List.map pat params; clause_body = exp clause_body };
  }

let dec typed =
  match dec typed with
  | decided -> Ok decided
  | exception Refused error -> Error error
