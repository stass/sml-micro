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
   stands in and the cell keeps what the pattern tests.

   The work of one match is counted as design 8 states it: the cells of
   every row built and the arguments of every jump, against [limit], the
   module's one refusal, raised as [Too_large] and caught by [program].
   The rest of the work is bounded by that count up to logarithmic
   factors (sorts, map lookups, set unions): cells are arrays, so
   weighing a column walks the rows of a matrix whose cells were counted
   when it was built; a switch sorts its
   rows by the value they name once and hands each case its rows, and a
   case of no columns takes only its first row, the one its jump reads;
   a row carries its join point's parameters; and [compile] returns the
   variables its tree reads, so a case learns which payload fields to
   read from its subtree, not by a search of it.
   Entry point: [program], at the end. *)

type column_choice = Heuristic | Leftmost

let max_work = 65_536

type error = { span : Span.t; limit : int }

exception Too_large of Span.t

let describe_error error =
  Printf.sprintf
    "the match takes more than %d cells to compile to a decision tree; \
     split it into nested matches"
    error.limit

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* What the pass knows of the program: the supply of new variables, the
   column choice, the work limit and the constructors of each datatype,
   in declaration order. *)
type env = {
  names : Core_name.supply;
  choice : column_choice;
  limit : int;
  datatypes : Core_ir.constructor_declaration array Datatype_map.t;
}

(* One match being compiled: [at] locates it, and [work] counts the cells
   and jump arguments made so far. *)
type cx = { env : env; at : Span.t; mutable work : int }

(* What a row tests at one column. *)
type cell =
  | Any
  | Scalar of Core_ir.constant  (** an integer, [bool] or character *)
  | Built of {
      constructor : Core_ir.constructor;
      payload : Core_ir.pattern list;
    }

(* A row: its cells, one for each column of its matrix, never changed
   once made; its rule, the index of the rule's join point; and the
   join point's parameters, which its jump passes. *)
type row = {
  cells : cell array;
  bound : Core_ir.operand Var_map.t;
  rule : int;
  parameters : Core_name.var list;
}

(* The value a case names. *)
type head =
  | Scalar_head of Core_ir.constant
  | Constructor_head of Core_ir.constructor

(* A row with its position among the rows of its matrix. *)
type placed = { position : int; row : row }

(* The rows of a matrix seen from one column: [groups], one for each
   value the rows test there, and [untested], the rows that do not test
   it. *)
type group = { head : head; named : placed list }

type by_head = { groups : group list; untested : placed list }

(* A tree and the variables it reads: the subjects of its switches and
   the arguments of its jumps. *)
type built = { tree : Core_ir.tree; reads : Var_set.t }

type built_case = { case : Core_ir.case; case_reads : Var_set.t }

let spend cx amount =
  cx.work <- cx.work + amount;
  if cx.work > cx.env.limit then raise (Too_large cx.at)

(* Types and declarations *)

let operand_leaf (operand : Core_ir.operand) : Core_type.leaf =
  match operand with
  | Var var -> Core_name.var_type var
  | Constant (Integer { integer; _ }) -> Integer integer
  | Constant (Bool _) -> Bool
  | Constant (Char _) -> Char
  | Constant (Float pattern) -> Float (Float_pattern.format pattern)
  | Constant (Constructed { constructor; _ }) -> Datatype constructor.datatype
  | Constant (Object { object_type; _ }) -> object_type

let operand_reads (operand : Core_ir.operand) reads =
  match operand with
  | Var var -> Var_set.add var reads
  | Constant _ -> reads

let constructors cx datatype =
  match Datatype_map.find_opt datatype cx.env.datatypes with
  | Some constructors -> constructors
  | None -> Internal_error.at cx.at "a match on an undeclared datatype"

let payload_types cx ({ datatype; index } : Core_ir.constructor) =
  let constructors = constructors cx datatype in
  if index < 0 || index >= Array.length constructors then
    Internal_error.at cx.at "a pattern of an undeclared constructor";
  constructors.(index).payload_types

(* [complete cx leaf heads]: the distinct [heads] name every value of
   [leaf], a [bool] or a datatype, so the switch needs no default.  An
   integer or character switch always has one. *)
let complete cx (leaf : Core_type.leaf) heads =
  match leaf with
  | Bool -> List.compare_length_with heads 2 = 0
  | Datatype datatype ->
      List.compare_length_with heads
        (Array.length (constructors cx datatype))
      = 0
  | Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Function _ -> false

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
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Function _ ->
      false

(* Rows *)

(* [cell_of bound column pattern] is what [pattern] tests at [column],
   with the variables it binds there added to [bound].  A constant of a
   datatype tests its constructor and payload as a pattern would. *)
let rec cell_of bound column (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard -> (bound, Any)
  | Pat_bind { var; pattern } ->
      cell_of (Var_map.add var column bound) column pattern
  | Pat_constructor { constructor; payload } ->
      (bound, Built { constructor; payload })
  | Pat_constant (Constructed { constructor; payload }) ->
      let payload = List.map (fun c -> Core_ir.Pat_constant c) payload in
      (bound, Built { constructor; payload })
  | Pat_constant ((Integer _ | Bool _ | Char _) as scalar) ->
      (bound, Scalar scalar)
  | Pat_constant (Object _) ->
      Internal_error.unlocated "an object constant in a pattern, which lowering never makes"
  | Pat_constant (Float _) ->
      Internal_error.unlocated "a float constant in a pattern, which typing refuses"

(* [cells_of cx bound columns patterns] is the cells of [patterns], one
   for each of [columns], with the variables they bind added to
   [bound]. *)
let cells_of cx bound columns patterns =
  if List.compare_lengths columns patterns <> 0 then
    Internal_error.at cx.at "a rule with a pattern for each leaf it lacks";
  let bound, cells =
    List.fold_left2
      (fun (bound, cells) column pattern ->
        let bound, cell = cell_of bound column pattern in
        (bound, cell :: cells))
      (bound, []) columns patterns
  in
  (bound, Array.of_list (List.rev cells))

(* [make_row cx ~rule ~parameters columns patterns] is the row of
   [rule], whose join point takes [parameters] and whose [patterns] test
   [columns]. *)
let make_row cx ~rule ~parameters columns patterns =
  let bound, cells = cells_of cx Var_map.empty columns patterns in
  spend cx (Array.length cells);
  { cells; bound; rule; parameters }

let tests = function Any -> false | Scalar _ | Built _ -> true

let cell_at cx index row =
  if index < 0 || index >= Array.length row.cells then
    Internal_error.at cx.at "a row narrower than its matrix";
  row.cells.(index)

let column_at cx index columns =
  if index < 0 || index >= Array.length columns then
    Internal_error.at cx.at "a column outside its matrix";
  columns.(index)

(* [replace cx index array inner] is [array] with its element at [index]
   replaced by the elements of [inner], in their order. *)
let replace cx index array inner =
  let width = Array.length array in
  if index < 0 || index >= width then
    Internal_error.at cx.at "a column outside its matrix";
  Array.concat
    [
      Array.sub array 0 index;
      inner;
      Array.sub array (index + 1) (width - index - 1);
    ]

(* Heads *)

let compare_scalar cx (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b -> Exact.compare a.value b.value
  | Bool a, Bool b -> Bool.compare a b
  | Char a, Char b -> Source_text.compare_character a b
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ ->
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

(* [by_head cx index rows] is [rows] seen from column [index]: the groups
   in ascending order of the constant or declaration order of the
   constructor they name, and the rows of each group, and the rows that
   do not test the column, in row order.  One sort of the rows that test
   the column, stable so each group keeps its rows' order. *)
let by_head cx index rows =
  let placed = List.mapi (fun position row -> { position; row }) rows in
  let tested, untested =
    List.partition_map
      (fun placed ->
        match head_of (cell_at cx index placed.row) with
        | Some head -> Left (head, placed)
        | None -> Right placed)
      placed
  in
  let sorted =
    List.stable_sort (fun (a, _) (b, _) -> compare_head cx a b) tested
  in
  let gather groups (head, placed) =
    match groups with
    | group :: rest when compare_head cx group.head head = 0 ->
        { group with named = placed :: group.named } :: rest
    | _ :: _ | [] -> { head; named = [ placed ] } :: groups
  in
  let groups =
    List.fold_left gather [] sorted
    |> List.rev_map (fun group -> { group with named = List.rev group.named })
  in
  { groups; untested }

let heads groups = List.map (fun group -> group.head) groups

(* [case_rows columns named untested] is the rows a case or a default
   takes into its matrix of [columns]: those that name its value and
   those that do not test its column, in row order.  A matrix of no
   columns jumps to its first row and reads no other, so only that one
   is taken; its other rows would have no cells to count. *)
let case_rows columns named untested =
  let width = Array.length columns in
  let rec merge merged named untested =
    match (named, untested) with
    | [], rest | rest, [] -> List.rev_append merged rest
    | a :: named', b :: untested' ->
        if a.position < b.position then merge (a :: merged) named' untested
        else merge (b :: merged) named untested'
  in
  let placed =
    if width > 0 then merge [] named untested
    else
      match (named, untested) with
      | a :: _, b :: _ -> [ (if a.position < b.position then a else b) ]
      | first :: _, [] | [], first :: _ -> [ first ]
      | [], [] -> []
  in
  List.map (fun placed -> placed.row) placed

(* The column *)

(* [prefix cx index rows] is how many rows from the top test column
   [index] before the first that does not. *)
let prefix cx index rows =
  let rec count n = function
    | row :: rest when tests (cell_at cx index row) -> count (n + 1) rest
    | _ :: _ | [] -> n
  in
  count 0 rows

(* How a switch on a column weighs: the rows from the top that test it,
   and the subtrees it has, its cases and its default if it needs one. *)
type weight = { column : int; prefix : int; branches : int }

let weigh cx columns rows index =
  let heads = heads (by_head cx index rows).groups in
  let leaf = operand_leaf (column_at cx index columns) in
  let default = if complete cx leaf heads then 0 else 1 in
  {
    column = index;
    prefix = prefix cx index rows;
    branches = List.length heads + default;
  }

(* [choose cx columns rows first] is the column to switch on, one that the
   first row tests: by [cx.env.choice], the leftmost, or the one with the
   longest prefix, then the fewest branches, then the leftmost.  Weighing
   a column walks the rows once and sorts those that test it, so weighing
   every column the first row tests costs the matrix's cells, already
   counted, times the logarithm of its rows. *)
let choose cx columns rows first =
  let candidates =
    List.filter
      (fun index -> tests (cell_at cx index first))
      (List.init (Array.length first.cells) Fun.id)
  in
  (* [better a b]: column [a] beats [b], which lies left of it. *)
  let better a b =
    if not (Int.equal a.prefix b.prefix) then a.prefix > b.prefix
    else a.branches < b.branches
  in
  match (cx.env.choice, candidates) with
  | _, [] -> Internal_error.at cx.at "a switch for a row that tests nothing"
  | Leftmost, index :: _ -> index
  | Heuristic, index :: rest ->
      let weigh = weigh cx columns rows in
      let best =
        List.fold_left
          (fun best i ->
            let weight = weigh i in
            if better weight best then weight else best)
          (weigh index) rest
      in
      best.column

(* Specialized rows *)

(* [specialize cx index ~fields ~payload row] is [row] with its cell at
   [index] replaced by the cells of its [payload] patterns at the columns
   [fields]. *)
let specialize cx index ~fields ~payload row =
  let bound, inner =
    cells_of cx row.bound fields (payload (cell_at cx index row))
  in
  let cells = replace cx index row.cells inner in
  spend cx (Array.length cells);
  { row with cells; bound }

(* [drop cx index row] is [row] without its cell at [index], which tests
   nothing or a scalar, a value with no payload to put in its place. *)
let drop cx index row =
  specialize cx index ~fields:[] ~payload:(fun _ -> []) row

(* The tree *)

let case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

(* [compile cx columns rows] is the tree that selects the first of [rows]
   matching the values of [columns], with the variables it reads. *)
let rec compile cx columns rows : built =
  match rows with
  | [] -> Internal_error.at cx.at "a match whose rules miss a value"
  | first :: _ when not (Array.exists tests first.cells) -> jump cx first
  | first :: _ -> switch cx columns rows (choose cx columns rows first)

(* [jump cx row] passes the join point of [row]'s rule the operands its
   variables were bound to. *)
and jump cx row : built =
  let argument var =
    match Var_map.find_opt var row.bound with
    | Some operand -> operand
    | None -> Internal_error.at cx.at "a rule's variable bound nowhere"
  in
  spend cx (List.length row.parameters);
  let arguments = List.map argument row.parameters in
  {
    tree = Jump { join = row.rule; arguments };
    reads = List.fold_right operand_reads arguments Var_set.empty;
  }

(* [switch cx columns rows index]: each value the rows test at column
   [index] has a case of the rows that name it or do not test the column,
   and the rows that do not test it make the default. *)
and switch cx columns rows index : built =
  let subject = column_at cx index columns in
  let leaf = operand_leaf subject in
  let { groups; untested } = by_head cx index rows in
  let heads = heads groups in
  let cases =
    List.map
      (fun group -> case cx columns index group.head group.named untested)
      groups
  in
  let reads =
    List.fold_left
      (fun reads case -> Var_set.union reads case.case_reads)
      (operand_reads subject Var_set.empty)
      cases
  in
  let cases = List.map (fun case -> case.case) cases in
  if complete cx leaf heads then
    { tree = Switch { subject; cases; default = None }; reads }
  else if not (List.is_empty untested) then
    let columns = replace cx index columns [||] in
    let rows =
      case_rows columns [] untested
      |> List.map (drop cx index)
    in
    let default = compile cx columns rows in
    {
      tree = Switch { subject; cases; default = Some default.tree };
      reads = Var_set.union reads default.reads;
    }
  else { tree = last_case_default cx leaf heads subject cases; reads }

(* No row reaches the default of an integer or character switch whose
   cases name every value: its last case becomes the default. *)
and last_case_default cx leaf heads subject cases : Core_ir.tree =
  match List.rev cases with
  | last :: others when every_value leaf heads ->
      let default = Some (case_tree last) in
      Switch { subject; cases = List.rev others; default }
  | _ :: _ | [] -> Internal_error.at cx.at "a match whose rules miss a value"

(* [case cx columns index head named untested] is the case of [head] in a
   switch on column [index], whose rows are the [named] that name [head]
   and the [untested] that do not test the column: the column replaced
   by the payload leaves of [head], of which the case reads those its
   subtree reads. *)
and case cx columns index head named untested : built_case =
  match head with
  | Scalar_head value ->
      let columns = replace cx index columns [||] in
      let rows =
        case_rows columns named untested
        |> List.map (drop cx index)
      in
      let subtree = compile cx columns rows in
      {
        case = Value_case { value; tree = subtree.tree };
        case_reads = subtree.reads;
      }
  | Constructor_head constructor ->
      let fields =
        List.map
          (fun leaf -> Core_name.var cx.env.names "field" leaf cx.at)
          (payload_types cx constructor)
      in
      let payload = function
        | Built { payload; _ } -> payload
        | Any | Scalar _ -> List.map (fun _ -> Core_ir.Pat_wildcard) fields
      in
      let field_operands = List.map (fun var -> Core_ir.Var var) fields in
      let columns = replace cx index columns (Array.of_list field_operands) in
      let rows =
        case_rows columns named untested
        |> List.map (specialize cx index ~fields:field_operands ~payload)
      in
      let subtree = compile cx columns rows in
      let read var =
        if Var_set.mem var subtree.reads then Some var else None
      in
      {
        case =
          Constructor_case
            { constructor; fields = List.map read fields; tree = subtree.tree };
        case_reads = List.fold_right Var_set.remove fields subtree.reads;
      }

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
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Call_with_environment _ | Fn _ | Call_value _ ->
      binding

and join env (join : Core_ir.join) : Core_ir.join =
  { join with join_body = block env join.join_body }

(* [decision env span subjects rules]: the rules' blocks, their own
   matches compiled first, become join points, and the tree compiles the
   matrix of the rules' patterns. *)
and decision env span subjects rules : Core_ir.computation =
  let joined =
    List.map
      (fun (rule : Core_ir.rule) ->
        let join : Core_ir.join =
          {
            join_parameters = bound_by rule.patterns;
            join_body = block env rule.body;
          }
        in
        (rule.patterns, join))
      rules
  in
  let cx = { env; at = span; work = 0 } in
  let rows =
    List.mapi
      (fun rule (patterns, (join : Core_ir.join)) ->
        make_row cx ~rule ~parameters:join.join_parameters subjects patterns)
      joined
  in
  let joins = List.map snd joined in
  Decide { joins; tree = (compile cx (Array.of_list subjects) rows).tree }

let func env (func : Core_ir.func) = { func with body = block env func.body }

let program names choice ~limit checked =
  let program = Core_check.program checked in
  let datatypes =
    List.fold_left
      (fun datatypes (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared
          (Array.of_list declaration.constructors)
          datatypes)
      Datatype_map.empty program.datatypes
  in
  let env = { names; choice; limit; datatypes } in
  match List.map (func env) program.functions with
  | functions -> Ok { program with functions }
  | exception Too_large span -> Error { span; limit }
