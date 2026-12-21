(* Match_compile: each match of a validated program becomes a decision,
   built by Maranget's compilation of a clause matrix.

   The matrix of one match: [columns] are the operands still to test, the
   subjects at first and then payload leaves, and [rows] the rules that
   can still match, in rule order, each with one cell for each column and
   the variables its patterns have bound so far, each to the operand of
   its column.  [compile] jumps to the first row's rule when that row
   tests nothing more and has no guard; when it has one, a copy of the
   guard is tested there, its pass jumping to the rule and its fail
   compiling the rows after it on the same columns.  Otherwise it
   switches on a column the first row tests: each case compiles the rows
   that agree with it, the column replaced by the case's payload leaves,
   and the default the rows that do not test the column, the column
   removed.  Rows keep their order through every step, so the jump is to
   the first rule that matches and whose guard passes.

   A cell never holds a [Pat_bind]: making a row moves each binding to
   [bound], so the binding pattern's variable is bound to the column it
   stands in and the cell keeps what the pattern tests.

   The work of one match is the count the limit is stated in: the cells
   of every row built, the arguments of every jump and the bindings,
   operands and pattern nodes of every guard copy, with the work of the
   matches inside
   those copies, against [limit], the module's one refusal, raised as
   [Too_large] and caught by [program].  The rest of the work is bounded
   by that count up to logarithmic factors (sorts, map lookups, set
   unions): cells are arrays, so weighing a column walks the rows of a
   matrix whose cells were counted when it was built; a switch sorts its
   rows by the value they name once and hands each case its rows, and a
   case of no columns takes only its rows through the first unguarded
   one, the last a guard's failure can reach; a row carries its join
   point's parameters; and [compile] returns the variables its tree
   reads, so a case learns which payload fields to read from its
   subtree, not by a search of it.
   Entry point: [program], at the end. *)

type column_choice = Heuristic | Leftmost

let max_work = 65_536

type error = { span : Span.t; limit : int }

exception Too_large of Span.t

let describe_error error =
  Printf.sprintf
    "the match takes more than %d cells to compile to a decision tree, \
     counting the code of each guard once for each path that reaches its \
     rule; split it into nested matches, or move a large guard into a \
     function so that each copy is one call"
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

(* The work of one match: [owner] locates the match, and [spent] counts
   the cells, jump arguments and guard copies made so far, the copies'
   own matches included. *)
type budget = { owner : Span.t; mutable spent : int }

(* One match being compiled: [at] locates it, and [budget] is the work it
   counts toward, its own or, inside a guard copy, the copying match's. *)
type cx = { env : env; at : Span.t; budget : budget }

(* What a row tests at one column. *)
type cell =
  | Any
  | Scalar of Core_ir.constant  (** an integer, [bool] or character *)
  | Built of {
      constructor : Core_ir.constructor;
      payload : Core_ir.pattern list;
    }

(* A row: its cells, one for each column of its matrix, never changed
   once made; its rule, the index of the rule's join point; the join
   point's parameters, which its jump passes; and its rule's guard. *)
type row = {
  cells : cell array;
  bound : Core_ir.operand Var_map.t;
  rule : int;
  parameters : Core_name.var list;
  guard : Core_ir.block option;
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

(* A copy of a guard being made: [from_tree] maps each variable of the rule
   to the operand the tree bound it to; [renamed] maps those and each
   variable the guard defines to its new one; [copy_reads] collects the
   variables the tree bound that the copy reads. *)
type copying = {
  cx : cx;
  from_tree : Core_ir.operand Var_map.t;
  mutable renamed : Core_ir.operand Var_map.t;
  mutable copy_reads : Var_set.t;
  mutable regions : (Core_name.region * Core_name.region) list;
      (** each region a region block of the copy opens, with the new
          region its copy opens instead *)
}

let spend cx amount =
  cx.budget.spent <- cx.budget.spent + amount;
  if cx.budget.spent > cx.env.limit then raise (Too_large cx.budget.owner)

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
   not fit [Int64] and wraps to -1, which only a count of no heads would
   equal, so no heads is answered first. *)
let every_value (leaf : Core_type.leaf) heads =
  let named = Int64.of_int (List.length heads - 1) in
  (not (List.is_empty heads))
  &&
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
let make_row cx ~rule ~parameters ~guard columns patterns =
  let bound, cells = cells_of cx Var_map.empty columns patterns in
  spend cx (Array.length cells);
  { cells; bound; rule; parameters; guard }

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

(* [through_unguarded rows] is [rows] up to the first without a guard,
   that one included: a matrix of no columns reads no row after it. *)
let rec through_unguarded = function
  | [] -> []
  | ({ row = { guard = None; _ }; _ } as first) :: _ -> [ first ]
  | ({ row = { guard = Some _; _ }; _ } as first) :: rest ->
      first :: through_unguarded rest

(* [case_rows columns named untested] is the rows a case or a default
   takes into its matrix of [columns]: those that name its value and
   those that do not test its column, in row order.  A matrix of no
   columns tries its guarded rows in order and jumps to its first
   unguarded row, so only the rows through that one are taken; the
   others would have no cells to count. *)
let case_rows columns named untested =
  let width = Array.length columns in
  let rec merge merged named untested =
    match (named, untested) with
    | [], rest | rest, [] -> List.rev_append merged rest
    | a :: named', b :: untested' ->
        if a.position < b.position then merge (a :: merged) named' untested
        else merge (b :: merged) named untested'
  in
  let placed = merge [] named untested in
  let placed = if width > 0 then placed else through_unguarded placed in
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

let case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

(* [compile cx columns rows] is the tree that selects the first of [rows]
   matching the values of [columns], with the variables it reads. *)
let rec compile cx columns rows : built =
  match rows with
  | [] -> Internal_error.at cx.at "a match whose rules miss a value"
  | first :: rest when not (Array.exists tests first.cells) -> (
      match first.guard with
      | None -> jump cx first
      | Some guard -> guarded cx columns first guard rest)
  | first :: _ -> switch cx columns rows (choose cx columns rows first)

(* [guarded cx columns first guard rest]: [first] matches unless its
   [guard] is false, and then the rows after it are tried on what the
   tree knows here, testing nothing again. *)
and guarded cx columns first guard rest : built =
  let guard, guard_reads = guard_copy cx first.bound guard in
  let pass = jump cx first in
  let fail = compile cx columns rest in
  {
    tree = Guard { guard; pass = pass.tree; fail = fail.tree };
    reads = Var_set.union guard_reads (Var_set.union pass.reads fail.reads);
  }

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
  else if every_value leaf heads then
    { tree = last_case_default cx subject cases; reads }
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
  else Internal_error.at cx.at "a match whose rules miss a value"

(* No value reaches the default of an integer or character switch whose
   cases name every value, whatever rows do not test the subject: those
   rows are already in every case.  The last case becomes the default. *)
and last_case_default cx subject cases : Core_ir.tree =
  match List.rev cases with
  | last :: others ->
      let default = Some (case_tree last) in
      Switch { subject; cases = List.rev others; default }
  | [] -> Internal_error.at cx.at "a switch with no case"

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

(* Guard copies *)

(* [guard_copy cx bound guard] is a copy of [guard], a block lowering made
   and match compilation has not, with the variables its rule binds
   replaced by the operands [bound] gives them and every variable it
   defines new, as is every region it opens, and the variables the copy
   reads of what the tree binds.  Each binding, operand and pattern node
   copied counts one toward the match's work, and the copy's own matches are
   compiled
   against that work too, so the copies on every path, nested ones
   included, stay under one limit. *)
and guard_copy cx bound guard =
  let copying =
    {
      cx;
      from_tree = bound;
      renamed = bound;
      copy_reads = Var_set.empty;
      regions = [];
    }
  in
  let copied = copy_block copying guard in
  (block cx.env ~budget:(Some cx.budget) copied, copying.copy_reads)

and copy_block copying (b : Core_ir.block) : Core_ir.block =
  let bindings = List.map (copy_binding copying) b.bindings in
  { bindings; result = List.map (copy_operand copying) b.result }

and copy_operand copying (operand : Core_ir.operand) : Core_ir.operand =
  spend copying.cx 1;
  match operand with
  | Constant _ -> operand
  | Var var -> (
      match Var_map.find_opt var copying.renamed with
      | Some operand ->
          if Var_map.mem var copying.from_tree then
            copying.copy_reads <- operand_reads operand copying.copy_reads;
          operand
      | None -> operand)

and copy_var copying var =
  let copy =
    Core_name.var copying.cx.env.names (Core_name.var_name var)
      (Core_name.var_type var) (Core_name.var_span var)
  in
  copying.renamed <- Var_map.add var (Core_ir.Var copy) copying.renamed;
  copy

and copy_binding copying (binding : Core_ir.binding) : Core_ir.binding =
  spend copying.cx 1;
  let computation = copy_computation copying binding.computation in
  { binding with computation; defined = List.map (copy_var copying) binding.defined }

and copy_computation copying (computation : Core_ir.computation) :
    Core_ir.computation =
  match computation with
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      Core_tree.map_regions (copy_region copying)
        (Core_tree.map_operands (copy_operand copying) computation)
  | Match { subjects; rules } ->
      let subjects = List.map (copy_operand copying) subjects in
      Match { subjects; rules = List.map (copy_rule copying) rules }
  | Decide _ ->
      Internal_error.at copying.cx.at "a guard compiled before its copy"
  | Region_block { region; limit; body } ->
      let copy =
        Core_name.region copying.cx.env.names (Core_name.region_binder region)
          (Core_name.region_span region)
      in
      copying.regions <- (region, copy) :: copying.regions;
      let limit = Core_tree.map_limit (copy_operand copying) limit in
      Region_block { region = copy; limit; body = copy_block copying body }

(* [copy_region copying region]: the copy's region for [region], which is
   [region] itself where the copy does not open it (the function's region
   or a block's around the match). *)
and copy_region copying region =
  match
    List.find_opt
      (fun (opened, _) -> Core_name.same_region opened region)
      copying.regions
  with
  | Some (_, copy) -> copy
  | None -> region

and copy_rule copying (rule : Core_ir.rule) : Core_ir.rule =
  let patterns = List.map (copy_pattern copying) rule.patterns in
  let guard = Option.map (copy_block copying) rule.guard in
  { patterns; guard; body = copy_block copying rule.body }

and copy_pattern copying (pattern : Core_ir.pattern) : Core_ir.pattern =
  spend copying.cx 1;
  match pattern with
  | Pat_wildcard | Pat_constant _ -> pattern
  | Pat_constructor r ->
      Pat_constructor
        { r with payload = List.map (copy_pattern copying) r.payload }
  | Pat_bind { var; pattern } ->
      let var = copy_var copying var in
      Pat_bind { var; pattern = copy_pattern copying pattern }

(* The program *)

(* [block env ~budget body] is [body] with each of its matches compiled,
   against [budget] when it is given (a guard copy's matches count toward
   the match that copies it), and otherwise each against work of its
   own. *)
and block env ~budget (body : Core_ir.block) : Core_ir.block =
  { body with bindings = List.map (binding env ~budget) body.bindings }

and binding env ~budget (binding : Core_ir.binding) : Core_ir.binding =
  match binding.computation with
  | Match { subjects; rules } ->
      {
        binding with
        computation = decision env ~budget binding.span subjects rules;
      }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Call_with_environment _ | Fn _ | Call_value _ | Decide _ | Region_block _ ->
      { binding with computation = Core_tree.map_sub_blocks (block env ~budget) binding.computation }

(* [decision env ~budget span subjects rules]: the rules' blocks, their
   own matches compiled first, become join points, and the tree compiles
   the matrix of the rules' patterns, each guard copied where the tree
   tries it, all against [budget] when it is given. *)
and decision env ~budget span subjects rules : Core_ir.computation =
  let joined =
    List.map
      (fun (rule : Core_ir.rule) ->
        let join : Core_ir.join =
          {
            join_parameters = bound_by rule.patterns;
            join_body = block env ~budget rule.body;
          }
        in
        (rule, join))
      rules
  in
  let budget =
    match budget with
    | Some budget -> budget
    | None -> { owner = span; spent = 0 }
  in
  let cx = { env; at = span; budget } in
  let rows =
    List.mapi
      (fun index ((rule : Core_ir.rule), (join : Core_ir.join)) ->
        make_row cx ~rule:index ~parameters:join.join_parameters
          ~guard:rule.guard subjects rule.patterns)
      joined
  in
  let joins = List.map snd joined in
  Decide { joins; tree = (compile cx (Array.of_list subjects) rows).tree }

let func env (func : Core_ir.func) =
  { func with body = block env ~budget:None func.body }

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
