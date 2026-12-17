(* Match_compile: each match of a validated program becomes a decision,
   built by Maranget's compilation of a clause matrix (design 8, "Match
   compilation").

   The matrix of one match: [columns] are the operands still to test, the
   subjects at first and then payload leaves, and [rows] the rules that
   can still match, in rule order, each with one cell for each column and
   the variables its patterns have bound so far, each to the operand of
   its column.  [compile] jumps to the first row's rule when that row
   tests nothing more, and otherwise switches on a column the first row
   tests: each case compiles the rows that agree with it, the column
   replaced by the case's payload leaves, and the default the rows that
   do not test the column, the column removed.  Rows keep their order
   through every step, so the jump is to the first rule that matches.

   A cell never holds a [Pat_bind]: making a row moves each binding to
   [bound], so the binding pattern's variable is bound to the column it
   stands in and the cell keeps what the pattern tests.  Every cell and
   jump argument made is counted against [max_work], the module's one
   refusal, raised as [Too_large] and caught by [program].  Entry point:
   [program], at the end. *)

type column_choice = Heuristic | Leftmost

let max_work = 65_536

type error = { span : Span.t }

exception Too_large of Span.t

let describe_error (_ : error) =
  Printf.sprintf
    "the match takes more than %d cells to compile to a decision tree; \
     split it into nested matches"
    max_work

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

(* What the pass knows of the program: the supply of new variables, the
   column choice and the datatype declarations. *)
type env = {
  names : Core_name.supply;
  choice : column_choice;
  datatypes : Core_ir.datatype_declaration Datatype_map.t;
}

(* One match being compiled: [at] locates it, [parameters] are the
   parameters of each rule's join point in rule order, and [work] counts
   the cells and jump arguments made so far. *)
type cx = {
  env : env;
  at : Span.t;
  parameters : Core_name.var list list;
  mutable work : int;
}

(* What a row tests at one column. *)
type cell =
  | Any
  | Scalar of Core_ir.constant  (** an integer, [bool] or character *)
  | Built of {
      constructor : Core_ir.constructor;
      payload : Core_ir.pattern list;
    }

type row = {
  cells : cell list;
  bound : (Core_name.var * Core_ir.operand) list;
  rule : int;
}

(* The value a case names. *)
type head =
  | Scalar_head of Core_ir.constant
  | Constructor_head of Core_ir.constructor

let spend cx amount =
  cx.work <- cx.work + amount;
  if cx.work > max_work then raise (Too_large cx.at)

(* Types and declarations *)

let operand_leaf (operand : Core_ir.operand) : Core_type.leaf =
  match operand with
  | Var var -> Core_name.var_type var
  | Constant (Integer { integer; _ }) -> Integer integer
  | Constant (Bool _) -> Bool
  | Constant (Char _) -> Char
  | Constant (Constructed { constructor; _ }) -> Datatype constructor.datatype

let constructors cx datatype =
  match Datatype_map.find_opt datatype cx.env.datatypes with
  | Some (declaration : Core_ir.datatype_declaration) ->
      declaration.constructors
  | None -> Internal_error.at cx.at "a match on an undeclared datatype"

let payload_types cx ({ datatype; index } : Core_ir.constructor) =
  match List.nth_opt (constructors cx datatype) index with
  | Some (constructor : Core_ir.constructor_declaration) ->
      constructor.payload_types
  | None -> Internal_error.at cx.at "a pattern of an undeclared constructor"

(* [complete cx leaf heads]: the distinct [heads] name every value of
   [leaf], a [bool] or a datatype, so the switch needs no default.  An
   integer or character switch always has one. *)
let complete cx (leaf : Core_type.leaf) heads =
  match leaf with
  | Bool -> List.compare_length_with heads 2 = 0
  | Datatype datatype ->
      List.compare_lengths heads (constructors cx datatype) = 0
  | Integer _ | Char -> false

(* [every_value leaf heads]: the distinct [heads] name every value of an
   integer or character [leaf].  The count of a 64-bit type's values does
   not fit [Int64] and wraps to -1, which no count of heads equals. *)
let every_value (leaf : Core_type.leaf) heads =
  let named = Int64.of_int (List.length heads - 1) in
  match leaf with
  | Integer integer ->
      let range = Types.integer_range integer in
      Int64.equal named (Int64.add range.negative_limit range.positive_limit)
  | Char -> Int64.equal named 255L
  | Bool | Datatype _ -> false

(* Rows *)

(* [cell_of bound column pattern] is what [pattern] tests at [column],
   with the variables it binds there added to [bound].  A constant of a
   datatype tests its constructor and payload as a pattern would. *)
let rec cell_of bound column (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard -> (bound, Any)
  | Pat_bind { var; pattern } -> cell_of ((var, column) :: bound) column pattern
  | Pat_constructor { constructor; payload } ->
      (bound, Built { constructor; payload })
  | Pat_constant (Constructed { constructor; payload }) ->
      let payload = List.map (fun c -> Core_ir.Pat_constant c) payload in
      (bound, Built { constructor; payload })
  | Pat_constant ((Integer _ | Bool _ | Char _) as scalar) ->
      (bound, Scalar scalar)

(* [make_row cx ~rule ~bound columns patterns] is the row of [patterns],
   one for each column, as cells. *)
let make_row cx ~rule ~bound columns patterns =
  if List.compare_lengths columns patterns <> 0 then
    Internal_error.at cx.at "a rule with a pattern for each leaf it lacks";
  spend cx (List.length columns);
  let bound, cells =
    List.fold_left2
      (fun (bound, cells) column pattern ->
        let bound, cell = cell_of bound column pattern in
        (bound, cell :: cells))
      (bound, []) columns patterns
  in
  { cells = List.rev cells; bound; rule }

let tests = function Any -> false | Scalar _ | Built _ -> true

let cell_at cx index row =
  match List.nth_opt row.cells index with
  | Some cell -> cell
  | None -> Internal_error.at cx.at "a row narrower than its matrix"

(* [split_at cx index list] is the elements before [index], the one at
   it, and those after. *)
let split_at cx index list =
  let before = List.filteri (fun i _ -> i < index) list in
  let after = List.filteri (fun i _ -> i > index) list in
  match List.nth_opt list index with
  | Some at -> (before, at, after)
  | None -> Internal_error.at cx.at "a column outside its matrix"

(* Heads *)

let compare_scalar cx (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b -> Exact.compare a.value b.value
  | Bool a, Bool b -> Bool.compare a b
  | Char a, Char b -> Source_text.compare_character a b
  | (Integer _ | Bool _ | Char _ | Constructed _), _ ->
      Internal_error.at cx.at "one column of constants of two types"

let compare_head cx a b =
  match (a, b) with
  | Scalar_head a, Scalar_head b -> compare_scalar cx a b
  | Constructor_head a, Constructor_head b -> Int.compare a.index b.index
  | (Scalar_head _ | Constructor_head _), _ ->
      Internal_error.at cx.at "one column of constants and constructors"

let head_of = function
  | Any -> None
  | Scalar constant -> Some (Scalar_head constant)
  | Built { constructor; _ } -> Some (Constructor_head constructor)

(* [heads cx index rows] is the values the rows test at column [index],
   each once, constants in ascending order and constructors in
   declaration order. *)
let heads cx index rows =
  List.filter_map (fun row -> head_of (cell_at cx index row)) rows
  |> List.sort_uniq (compare_head cx)

(* The column *)

(* [prefix cx index rows] is how many rows from the top test column
   [index] before the first that does not. *)
let prefix cx index rows =
  let rec count n = function
    | row :: rest when tests (cell_at cx index row) -> count (n + 1) rest
    | _ :: _ | [] -> n
  in
  count 0 rows

(* [branches cx columns rows index] is how many subtrees a switch on
   column [index] has: its cases, and its default if it needs one. *)
let branches cx columns rows index =
  let heads = heads cx index rows in
  let (_, column, _) = split_at cx index columns in
  let default = if complete cx (operand_leaf column) heads then 0 else 1 in
  List.length heads + default

(* [choose cx columns rows first] is the column to switch on, one that the
   first row tests: by [cx.env.choice], the leftmost, or the one with the
   longest prefix, then the fewest branches, then the leftmost. *)
let choose cx columns rows first =
  let candidates =
    List.concat
      (List.mapi
         (fun index cell -> if tests cell then [ index ] else [])
         first.cells)
  in
  (* [better a b]: column [a] beats [b], which lies left of it. *)
  let better a b =
    let prefix_a = prefix cx a rows and prefix_b = prefix cx b rows in
    if not (Int.equal prefix_a prefix_b) then prefix_a > prefix_b
    else branches cx columns rows a < branches cx columns rows b
  in
  (* Weighing a candidate walks every row once for its prefix and once
     for its heads, each cell found by position. *)
  (match cx.env.choice with
  | Heuristic ->
      spend cx
        (2 * List.length candidates * List.length rows * List.length columns)
  | Leftmost -> ());
  match (cx.env.choice, candidates) with
  | _, [] -> Internal_error.at cx.at "a switch for a row that tests nothing"
  | Leftmost, index :: _ -> index
  | Heuristic, index :: rest ->
      List.fold_left
        (fun best i -> if better i best then i else best)
        index rest

(* The tree *)

let rec uses var (tree : Core_ir.tree) =
  let is_var (operand : Core_ir.operand) =
    match operand with
    | Var used -> Core_name.same_var used var
    | Constant _ -> false
  in
  match tree with
  | Jump { arguments; _ } -> List.exists is_var arguments
  | Switch { subject; cases; default } ->
      is_var subject
      || List.exists (fun case -> uses var (case_tree case)) cases
      || Option.fold ~none:false ~some:(uses var) default

and case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

(* [compile cx columns rows] is the tree that selects the first of [rows]
   matching the values of [columns]. *)
let rec compile cx columns rows : Core_ir.tree =
  match rows with
  | [] -> Internal_error.at cx.at "a match whose rules miss a value"
  | first :: _ when not (List.exists tests first.cells) -> jump cx first
  | first :: _ -> switch cx columns rows (choose cx columns rows first)

(* [jump cx row] passes the join point of [row]'s rule the operands its
   variables were bound to. *)
and jump cx row : Core_ir.tree =
  let parameters =
    match List.nth_opt cx.parameters row.rule with
    | Some parameters -> parameters
    | None -> Internal_error.at cx.at "a row of no rule"
  in
  let argument var =
    let named (bound, _) = Core_name.same_var bound var in
    match List.find_opt named row.bound with
    | Some (_, operand) -> operand
    | None -> Internal_error.at cx.at "a rule's variable bound nowhere"
  in
  spend cx (List.length parameters);
  Jump { join = row.rule; arguments = List.map argument parameters }

and switch cx columns rows index : Core_ir.tree =
  let before, subject, after = split_at cx index columns in
  let leaf = operand_leaf subject in
  let heads = heads cx index rows in
  let cases = List.map (case cx ~before ~after rows index) heads in
  let rest = List.filter (fun row -> not (tests (cell_at cx index row))) rows in
  let without row = { row with cells = remove cx index row.cells } in
  if complete cx leaf heads then Switch { subject; cases; default = None }
  else if not (List.is_empty rest) then
    let default = compile cx (before @ after) (List.map without rest) in
    Switch { subject; cases; default = Some default }
  else last_case_default cx leaf heads subject cases

(* No row reaches the default of an integer or character switch whose
   cases name every value: its last case becomes the default. *)
and last_case_default cx leaf heads subject cases : Core_ir.tree =
  match List.rev cases with
  | last :: others when every_value leaf heads ->
      let default = Some (case_tree last) in
      Switch { subject; cases = List.rev others; default }
  | _ :: _ | [] -> Internal_error.at cx.at "a match whose rules miss a value"

(* [case cx ~before ~after rows index head] is the case of [head] in a
   switch on column [index]: the rows that agree with [head] or do not
   test the column, the column replaced by the payload leaves the case
   reads. *)
and case cx ~before ~after rows index head : Core_ir.case =
  match head with
  | Scalar_head value ->
      let agrees = function
        | Any -> true
        | Scalar other -> compare_scalar cx value other = 0
        | Built _ -> false
      in
      let rows =
        specialize cx index rows agrees ~fields:[] ~payload:(fun _ -> [])
      in
      Value_case { value; tree = compile cx (before @ after) rows }
  | Constructor_head constructor ->
      let fields =
        List.map
          (fun leaf -> Core_name.var cx.env.names "field" leaf cx.at)
          (payload_types cx constructor)
      in
      let agrees = function
        | Any -> true
        | Built built -> Int.equal built.constructor.index constructor.index
        | Scalar _ -> false
      in
      let payload = function
        | Built built -> built.payload
        | Any | Scalar _ -> List.map (fun _ -> Core_ir.Pat_wildcard) fields
      in
      let field_operands = List.map (fun var -> Core_ir.Var var) fields in
      let rows =
        specialize cx index rows agrees ~fields:field_operands ~payload
      in
      let work = cx.work in
      let tree = compile cx (before @ field_operands @ after) rows in
      (* Each field's search walks the subtree, no larger than the work
         that built it. *)
      spend cx (List.length fields * (cx.work - work));
      let read var = if uses var tree then Some var else None in
      Constructor_case { constructor; fields = List.map read fields; tree }

(* [specialize cx index rows agrees ~fields ~payload] is the rows whose
   cell at [index] [agrees], that cell replaced by the cells of its
   [payload] patterns at the columns [fields]. *)
and specialize cx index rows agrees ~fields ~payload =
  List.filter_map
    (fun row ->
      let cell = cell_at cx index row in
      if not (agrees cell) then None
      else
        let before, _, after = split_at cx index row.cells in
        spend cx (List.length before + List.length after);
        let inner =
          make_row cx ~rule:row.rule ~bound:row.bound fields (payload cell)
        in
        Some { inner with cells = before @ inner.cells @ after })
    rows

and remove cx index cells =
  let before, _, after = split_at cx index cells in
  spend cx (List.length before + List.length after);
  before @ after

(* The program *)

(* [bound_by patterns] is the variables [patterns] bind, in the order they
   are written: the parameters of the rule's join point. *)
let bound_by patterns =
  let rec walk bound (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_wildcard | Pat_constant _ -> bound
    | Pat_constructor { payload; _ } -> List.fold_left walk bound payload
    | Pat_bind { var; pattern } -> walk (var :: bound) pattern
  in
  List.rev (List.fold_left walk [] patterns)

let rec block env (body : Core_ir.block) : Core_ir.block =
  { body with bindings = List.map (binding env) body.bindings }

and binding env (binding : Core_ir.binding) : Core_ir.binding =
  match binding.computation with
  | Match { subjects; rules } ->
      { binding with computation = decision env binding.span subjects rules }
  | Decide { joins; tree } ->
      let joins = List.map (join env) joins in
      { binding with computation = Decide { joins; tree } }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ -> binding

and join env (join : Core_ir.join) : Core_ir.join =
  { join with join_body = block env join.join_body }

(* [decision env span subjects rules]: the rules' blocks, their own
   matches compiled first, become join points, and the tree compiles the
   matrix of the rules' patterns. *)
and decision env span subjects rules : Core_ir.computation =
  let joins =
    List.map
      (fun (rule : Core_ir.rule) : Core_ir.join ->
        {
          join_parameters = bound_by rule.patterns;
          join_body = block env rule.body;
        })
      rules
  in
  let parameters =
    List.map (fun (join : Core_ir.join) -> join.join_parameters) joins
  in
  let cx = { env; at = span; parameters; work = 0 } in
  let rows =
    List.mapi
      (fun rule (r : Core_ir.rule) ->
        make_row cx ~rule ~bound:[] subjects r.patterns)
      rules
  in
  Decide { joins; tree = compile cx subjects rows }

let func env (func : Core_ir.func) = { func with body = block env func.body }

let program names choice checked =
  let program = Core_check.program checked in
  let datatypes =
    List.fold_left
      (fun datatypes (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared declaration datatypes)
      Datatype_map.empty program.datatypes
  in
  let env = { names; choice; datatypes } in
  match List.map (func env) program.functions with
  | functions -> Ok { program with functions }
  | exception Too_large span -> Error { span }
