(* Decide: one walk over a top-level declaration's tree, after its
   overloads have settled, that rebuilds it with every decision made.
   Each node keeps its type and span; only the decided parts change: an
   operation, a literal, a field's label.  The first literal its type
   refuses stops the walk ([Refused], caught by [dec] alone). *)

open Typed_tree

type pending_exp = (Primitive.reference, Ast.literal, Ast.label) exp_of

exception Refused of Type_error.t

let refuse span problem = raise (Refused { Type_error.span; problem })

(* A number literal's type: Infer gave it an overloaded variable the
   settled overloads have fixed to a type its use admits. *)
let integer_type span ty =
  match Types.view ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Integer integer -> integer
      | Float _ | Bool | Char | String | List | Option | Result | Ref | Array
      | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ ->
          Internal_error.at span "an integer literal not of an integer type")
  | Constructed { tycon = Datatype _ | Abstract _; _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at span "an integer literal not of an integer type"

let float_format span ty =
  match Types.view ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Float format -> format
      | Integer _ | Bool | Char | String | List | Option | Result | Ref | Array
      | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ ->
          Internal_error.at span "a float literal not of a float type")
  | Constructed { tycon = Datatype _ | Abstract _; _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at span "a float literal not of a float type"

(* An integer or word literal must fit its type; a float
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


(* A field's position by [positions], the lookup of the record or tuple
   type it is a field of: a record expression or pattern builds one map
   per node (Types.field_positions), so its n fields cost n lookups, not
   n scans; a selection looks up its one field (Types.field_position).
   Infer unified the type with a record type that has [label], and the
   settled declaration leaves no record type open. *)
let position span positions label : position =
  match positions label with
  | Some position -> position
  | None -> Internal_error.at span "a field its record type does not have"

let positioned span positions decide_value
    ({ label; value } : (Ast.label, _) field) : (position, _) field =
  let value = decide_value value in
  { label = position span positions label; value }

(* The walk binds every child before the next, in source order, so the
   first literal refused is the first in the source: OCaml evaluates the
   arguments of a constructor in no specified order. *)

let rec pat (node : (Ast.literal, Ast.label) pat_of) : Typed_tree.pat =
  let desc : Typed_tree.pat_desc =
    match node.desc with
    | Pat_wildcard -> Pat_wildcard
    | Pat_literal written -> Pat_literal (literal node.span node.ty written)
    | Pat_bind var -> Pat_bind var
    | Pat_con { con; arg } -> Pat_con { con; arg = Option.map pat arg }
    | Pat_tuple parts -> Pat_tuple (List.map pat parts)
    | Pat_record fields ->
        let positions = Types.field_positions node.ty in
        Pat_record (List.map (positioned node.span positions pat) fields)
    | Pat_list elements -> Pat_list (List.map pat elements)
    | Pat_as { var; pat = inner } -> Pat_as { var; pat = pat inner }
    | Pat_bits pattern -> Pat_bits pattern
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
    | Select { label; record } ->
        let record = exp record in
        let positions = Types.field_position record.ty in
        Select { label = position node.span positions label; record }
    | Record fields ->
        let positions = Types.field_positions node.ty in
        Record (List.map (positioned node.span positions exp) fields)
    | Sequence parts -> Sequence (List.map exp parts)
    | List elements -> List (List.map exp elements)
    | Let { decs; body } ->
        let decs = List.map dec decs in
        Let { decs; body = exp body }
    | Apply { func; arg } ->
        let func = exp func in
        Apply { func; arg = exp arg }
    | Andalso { left; right } ->
        let left = exp left in
        Andalso { left; right = exp right }
    | Orelse { left; right } ->
        let left = exp left in
        Orelse { left; right = exp right }
    | If { condition; consequent; alternative } ->
        let condition = exp condition in
        let consequent = exp consequent in
        If { condition; consequent; alternative = exp alternative }
    | While { condition; body } ->
        let condition = exp condition in
        While { condition; body = exp body }
    | Case { subject; rules; written } ->
        let subject = exp subject in
        Case { subject; rules = List.map rule rules; written }
    | Fn rules -> Fn (List.map rule rules)
    | Region_block { region; limit; body } ->
        let limit = exp limit in
        Region_block { region; limit; body = exp body }
    | At { exp = placed; region } -> At { exp = exp placed; region }
    | Build { destination; segments } ->
        let destination, segments =
          Typed_tree_walk.map_build exp destination segments
        in
        Build { destination; segments }
    | Parse
        { subject; layout; used; on_done; need; on_need; reason; offset;
          on_bad } ->
        let subject = exp subject in
        let layout = pat layout in
        let on_done = exp on_done in
        let on_need = exp on_need in
        Parse
          { subject; layout; used; on_done; need; on_need; reason; offset;
            on_bad = exp on_bad }
  in
  { node with desc }

and rule
    ({ pat = written; guard; body } :
      (Primitive.reference, Ast.literal, Ast.label) rule_of) : Typed_tree.rule
    =
  let pat = pat written in
  { pat; guard = Option.map exp guard; body = exp body }

and dec (node : (Primitive.reference, Ast.literal, Ast.label) dec_of) :
    Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings -> Val (List.map val_binding bindings)
    | Fun { functions; generalized } ->
        Fun { functions = List.map function_binding functions; generalized }
    | Datatype declarations -> Datatype declarations
    | Local { hidden; visible } ->
        let hidden = List.map dec hidden in
        Local { hidden; visible = List.map dec visible }
  in
  { node with desc }

and val_binding
    ({ pattern; definition; generalized } :
      (Primitive.reference, Ast.literal, Ast.label) val_binding_of) :
    Typed_tree.val_binding =
  let pattern = pat pattern in
  { pattern; definition = exp definition; generalized }

and function_binding
    ({ var; function_ty; clauses; annotations } :
      (Primitive.reference, Ast.literal, Ast.label) function_binding_of) :
    Typed_tree.function_binding =
  { var; function_ty; clauses = List.map clause clauses; annotations }

and clause
    (node : (Primitive.reference, Ast.literal, Ast.label) clause_of Ast.node) :
    Typed_tree.clause Ast.node =
  let { params; clause_guard; clause_body } = node.desc in
  let params = List.map pat params in
  {
    node with
    desc =
      {
        params;
        clause_guard = Option.map exp clause_guard;
        clause_body = exp clause_body;
      };
  }

let dec typed =
  match dec typed with
  | decided -> Ok decided
  | exception Refused error -> Error error
