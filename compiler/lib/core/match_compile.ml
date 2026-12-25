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
   removed.  A view's length is no switch: the first row's length
   pattern is a two-way test, and each column keeps what the tests of
   its path established of it, by which every later length pattern
   there is decided without a test where it can be.  Rows keep their
   order through every step, so the jump is to the first rule that
   matches and whose guard passes.  A guard's copy gives new leaves, and
   the jump where it passed passes them to the rule's join point after
   the variables the patterns bind.

   A bit pattern is a cell at its view's length, and the column of the
   length keeps what the path read of the view (Bit_column).  Once the
   length pattern is decided, the first row's literals and pins there are
   tested, a run of them at a time: literals by a switch on what the view
   holds, a run with a pin by a two-way test.  What a test, a guard or a
   jump reads of a view, the windows, the fields cut from them and the
   positions, is computed by a step at the first node that needs it, and
   every row below reads it from there.

   A cell never holds a [Pat_bind]: making a row moves each binding to
   [bound], so the binding pattern's variable is bound to the column it
   stands in and the cell keeps what the pattern tests.

   The work of one match is the count the limit is stated in: the cells
   of every row built, with the tests its bit patterns have left
   undecided, the fields of a bit pattern where its cell is made, the
   arguments of every jump, the bindings of every step and content test,
   and the bindings, operands and pattern nodes of every guard copy, with
   the work of the matches inside those copies, against the match's
   limit, raised as [Too_large] where it is passed.  A match that can
   share bit tests is compiled twice, each time against a count of its
   own: with each rule making its own tests, and then with the tests
   shared, against at most [max_growth] times what the first took
   ([decision]).  So a match costs at most the limit twice, and a shared
   tree is kept only where it takes little more work than the rules' own;
   the matches in its rules' blocks have counts of their own and are
   compiled once, before it.  A match past the limit both ways is the
   module's one refusal, caught by [program].

   The rest of the work is bounded by that count up to logarithmic
   factors (sorts, map lookups, set unions), but for the fields of a bit
   pattern: a node compares those of the first row's with each row's and
   with those of the patterns its path loaded windows for, a fixed number
   of times, and a jump looks through a row's, so there the bound is the
   count times the fields of the widest pattern: cells are arrays, so weighing a column walks the rows of
   a matrix whose cells were counted when it was built; a switch sorts its
   rows by the value they name once and hands each case its rows, and a
   case of no columns takes only its rows through the first unguarded
   one, the last a guard's failure can reach; a row carries its join
   point's parameters; and [compile] returns the variables its tree
   reads, so a case learns which payload fields to read from its
   subtree, not by a search of it.
   Entry point: [program], at the end. *)

type column_choice = Heuristic | Leftmost
type bit_tests = Shared | Each_rule

let max_work = 65_536

(* How many times the work of a match whose rules each make their own bit
   tests its tree that shares them may take.  Rows after a test are copied
   under both of its outcomes, so where the rules test different places
   the shared tree doubles with each rule.  Rules that agree on a prefix,
   a tag or a header take about as much work shared as not, for a fraction
   of the code, so 2 keeps their trees; a larger figure keeps, for the most
   part, trees that spend several times the rules' own code to save the
   loads of rules that share little.  Work is not code: each node counts
   the literals its rows have left, so rules that share more than some
   forty literals no window joins pass 2 though their tree is the smaller. *)
let max_growth = 2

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

module Int_set = Set.Make (Int)

(* What the pass knows of the program: the supply of new variables, the
   settings of its two switches, the work limit and the constructors of
   each datatype, in declaration order. *)
type env = {
  names : Core_name.supply;
  choice : column_choice;
  bit_tests : bit_tests;
  limit : int;
  datatypes : Core_ir.constructor_declaration array Datatype_map.t;
}

(* The work of one match: [owner] locates the match, [limit] is what it may
   take, and [spent] counts the cells, jump arguments and guard copies made
   so far, the copies' own matches included. *)
type budget = { owner : Span.t; limit : int; mutable spent : int }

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
  | Length of { bound : Core_ir.length_bound; subject : Core_ir.view_type }
      (** the length of a view, which no switch takes: a two-way test
          makes it, and arithmetic decides it where the path's tests of
          the column have ([length_test]) *)
  | Bits of Bit_column.cell
      (** at the length of a view: that test and those of the view's
          fields.  The cell stays when the path has decided them all, for
          the values it binds, and no switch removes its column. *)

(* What the path's tests of a column established of it as a view's
   length, in bits: at least [least], at most [most] where it is bound,
   and none of [excluded].  A column no length test has read knows
   nothing beyond a length's being at least 0. *)
type lengths = { least : int; most : int option; excluded : Int_set.t }

(* A column: the operand it tests and what the path established of it,
   and, where that is a view's length, what the path read of the view. *)
type column = { operand : Core_ir.operand; lengths : lengths; view : Bit_column.reads }

(* A row: its cells, one for each column of its matrix, never changed
   once made; its rule, the index of the rule's join point; the join
   point's parameters, which its jump passes; and its rule's guard. *)
type row = {
  cells : cell array;
  bound : Core_ir.operand Var_map.t;
  rule : int;
  parameters : Core_name.var list;
  guard : Core_ir.guard option;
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

(* A tree and the variables it reads of what is around it: the subjects
   of its switches, the arguments of its jumps, and what its guards, tests
   and steps read. *)
type built = { tree : Core_ir.tree; reads : Var_set.t }

type built_case = { case : Core_ir.case; case_reads : Var_set.t }

let spend cx amount =
  cx.budget.spent <- cx.budget.spent + amount;
  if cx.budget.spent > cx.budget.limit then raise (Too_large cx.budget.owner)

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
  | Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Owner | Writer | Function _
    ->
      false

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
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer | Function _
    ->
      false

(* Lengths *)

let new_column operand =
  {
    operand;
    lengths = { least = 0; most = None; excluded = Int_set.empty };
    view = Bit_column.nothing_read;
  }

(* The lengths in bits a view of type [subject] can have: whole bytes for
   a [bytes]. *)
let length_unit (subject : Core_ir.view_type) =
  match subject with Bytes_view -> 8 | Bits_view -> 1

(* [admits unit lengths length]: a view whose length is a multiple of
   [unit] can have [length] on a path that established [lengths]. *)
let admits unit lengths length =
  length >= lengths.least
  && Option.fold ~none:true ~some:(fun most -> length <= most) lengths.most
  && Int.equal (((length mod unit) + unit) mod unit) 0
  && not (Int_set.mem length lengths.excluded)

(* The smallest and the largest length [admits] gives, [None] for no
   bound: none at all where it gives none.  Each walks over the excluded
   lengths, at most one for each test the path made of the column. *)
let admitted unit lengths =
  let rec up length =
    if Option.fold ~none:false ~some:(fun most -> length > most) lengths.most then None
    else if admits unit lengths length then Some length
    else up (length + unit)
  in
  let rec down length =
    if length < lengths.least then None
    else if admits unit lengths length then Some length
    else down (length - unit)
  in
  let floor length = length - (((length mod unit) + unit) mod unit) in
  let ceiling length = floor (length + unit - 1) in
  match up (ceiling lengths.least) with
  | None -> None
  | Some smallest ->
      (* [smallest] is admitted and at most [most], so [down] finds a
         length at or above it. *)
      let largest most =
        match down (floor most) with
        | Some largest -> largest
        | None -> Internal_error.unlocated "an admitted length above the largest"
      in
      Some (smallest, Option.map largest lengths.most)

type verdict = Holds | Fails | Open

(* What a path's [lengths] admit for each type of view, computed once for
   all the rows an outcome decides. *)
type admitted_by_type = {
  bytes : (int * int option) option Lazy.t;
  bits : (int * int option) option Lazy.t;
}

let admitted_by_type lengths =
  {
    bytes = lazy (admitted (length_unit Bytes_view) lengths);
    bits = lazy (admitted (length_unit Bits_view) lengths);
  }

(* [decide subject bound lengths by_type]: whether every length a view of
   type [subject] can have on a path that established [lengths]
   ([by_type] gives its smallest and largest) is [bound], none is, or
   both remain.  A path no such length reaches holds every pattern: no
   subject takes it. *)
let decide (subject : Core_ir.view_type) (bound : Core_ir.length_bound) lengths by_type =
  let unit = length_unit subject in
  let admitted = match subject with Bytes_view -> by_type.bytes | Bits_view -> by_type.bits in
  match Lazy.force admitted with
  | None -> Holds
  | Some (smallest, largest) -> (
      match bound with
      | At_least length ->
          if smallest >= length then Holds
          else if Option.fold ~none:false ~some:(fun largest -> largest < length) largest
          then Fails
          else Open
      | Exactly length ->
          if not (admits unit lengths length) then Fails
          else if smallest = length && Option.equal Int.equal largest (Some length) then Holds
          else Open)

let at_most most length =
  Some (Option.fold ~none:length ~some:(Int.min length) most)

(* What a length test of [bound] establishes where it passes, and where
   it fails. *)
let passed (bound : Core_ir.length_bound) lengths =
  match bound with
  | At_least length -> { lengths with least = Int.max lengths.least length }
  | Exactly length ->
      { lengths with least = Int.max lengths.least length; most = at_most lengths.most length }

let failed (bound : Core_ir.length_bound) lengths =
  match bound with
  | At_least length -> { lengths with most = at_most lengths.most (length - 1) }
  | Exactly length -> { lengths with excluded = Int_set.add length lengths.excluded }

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
  | Pat_length { bound = length_bound; subject } ->
      (bound, Length { bound = length_bound; subject })
  | Pat_bits bits -> (bound, Bits (Bit_column.cell bits))

(* [cells_of cx bound columns patterns] is the cells of [patterns], one
   for each of [columns], with the variables they bind added to
   [bound].  Making the cell of a bit pattern counts its fields. *)
let cells_of cx bound columns patterns =
  if List.compare_lengths columns patterns <> 0 then
    Internal_error.at cx.at "a rule with a pattern for each leaf it lacks";
  let bound, cells =
    List.fold_left2
      (fun (bound, cells) (column : column) pattern ->
        let bound, cell = cell_of bound column.operand pattern in
        (match cell with
        | Bits bits -> spend cx (Bit_column.fields bits)
        | Any | Scalar _ | Built _ | Length _ -> ());
        (bound, cell :: cells))
      (bound, []) columns patterns
  in
  (bound, Array.of_list (List.rev cells))

(* The work a row of [cells] carries: one for each cell, and the tests its
   bit patterns have left undecided. *)
let row_work cells =
  let cell_work = function
    | Any | Scalar _ | Built _ | Length _ -> 1
    | Bits bits -> 1 + Bit_column.undecided bits
  in
  Array.fold_left (fun work cell -> work + cell_work cell) 0 cells

(* [make_row cx ~rule ~parameters columns patterns] is the row of
   [rule], whose join point takes [parameters] and whose [patterns] test
   [columns]. *)
let make_row cx ~rule ~parameters ~guard columns patterns =
  let bound, cells = cells_of cx Var_map.empty columns patterns in
  spend cx (row_work cells);
  { cells; bound; rule; parameters; guard }

let tests = function
  | Any -> false
  | Scalar _ | Built _ | Length _ -> true
  | Bits bits -> Bit_column.tests bits

(* The length pattern a cell still tests. *)
let length_tested = function
  | Length { bound; subject = _ } -> Some bound
  | Bits bits -> Bit_column.length bits
  | Any | Scalar _ | Built _ -> None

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

let head_of cx = function
  | Any -> None
  | Scalar constant -> Some (Scalar_head constant)
  | Built { constructor; _ } -> Some (Constructor_head constructor)
  | Length _ | Bits _ -> Internal_error.at cx.at "a switch on the length of a view"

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
        match head_of cx (cell_at cx index placed.row) with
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

(* A test the first row can make: a switch on a column, the comparison of
   a view's length at a column, or that of a run of its fields. *)
type test =
  | Switch_on of int
  | Length_of of int * Core_ir.length_bound
  | Contents_of of int * Bit_column.cell * Bit_column.run

(* The rows a value that reaches this node can still select, through the
   first that tests nothing and has no guard. *)
let rec live = function
  | [] -> []
  | row :: rest ->
      if Option.is_none row.guard && not (Array.exists tests row.cells) then [ row ]
      else row :: live rest

(* The bit patterns [rows] have at column [index]. *)
let bits_at cx index rows =
  List.filter_map
    (fun row ->
      match cell_at cx index row with
      | Bits bits -> Some bits
      | Any | Scalar _ | Built _ | Length _ -> None)
    rows

(* The tests the first row can make, in order: by column, and at a view's
   the length first, then the runs in field order. *)
let candidates cx columns rows first =
  let live = lazy (live rows) in
  let of_cell index cell =
    match cell with
    | Any -> []
    | Scalar _ | Built _ -> [ Switch_on index ]
    | Length { bound; subject = _ } -> [ Length_of (index, bound) ]
    | Bits bits ->
        let length =
          Option.map (fun bound -> Length_of (index, bound)) (Bit_column.length bits)
        in
        let column = column_at cx index columns in
        let runs =
          if Bit_column.tests bits then
            Bit_column.runs column.view bits (bits_at cx index (Lazy.force live))
          else []
        in
        Option.to_list length
        @ List.map (fun run -> Contents_of (index, bits, run)) runs
  in
  List.concat (List.mapi of_cell (Array.to_list first.cells))

(* How a test weighs: the rows from the top that make it, and the subtrees
   it has, a switch's cases and its default if it needs one. *)
type weight = { test : test; prefix : int; branches : int }

(* How many of [rows], from the top, [makes] holds for. *)
let prefix makes rows =
  let rec count n = function
    | row :: rest when makes row -> count (n + 1) rest
    | _ :: _ | [] -> n
  in
  count 0 rows

(* The groups of the literals of [run], a run of literals of the bit
   pattern [first]: the value a switch on it reads for each of [others], a
   column's bit patterns beside [first], that has literals there, in
   ascending order. *)
let literal_rows first run others =
  List.filter (Bit_column.makes ~first run) others
  |> List.map (fun ({ cell; shared = _ } : Bit_column.beside) ->
         (Bit_column.literal_value cell run, cell))
  |> List.sort_uniq (fun (a, _) (b, _) -> Exact.compare a b)

(* The bit patterns of [rows] beside that of [first], the first row, at
   each column, compared once for all the tests a node weighs. *)
let rows_beside cx columns rows first =
  let beside index =
    match cell_at cx index first with
    | Any | Scalar _ | Built _ | Length _ -> []
    | Bits first ->
        List.map
          (fun row ->
            match cell_at cx index row with
            | Bits bits -> Some (Bit_column.beside ~first bits)
            | Any | Scalar _ | Built _ | Length _ -> None)
          rows
  in
  Array.init (Array.length columns) (fun index -> lazy (beside index))

(* [weigh cx columns rows beside test]: [test], one the first of [rows]
   makes, with [beside] the [rows_beside] of that row. *)
let weigh cx columns rows beside test =
  match test with
  | Length_of (index, _) ->
      let tested row = Option.is_some (length_tested (cell_at cx index row)) in
      { test; prefix = prefix tested rows; branches = 2 }
  | Switch_on index ->
      let heads = heads (by_head cx index rows).groups in
      let leaf = operand_leaf (column_at cx index columns).operand in
      let default = if complete cx leaf heads then 0 else 1 in
      {
        test;
        prefix = prefix (fun row -> tests (cell_at cx index row)) rows;
        branches = List.length heads + default;
      }
  | Contents_of (index, first, run) ->
      let beside = Lazy.force beside.(index) in
      let makes = Option.fold ~none:false ~some:(Bit_column.makes ~first run) in
      let cases =
        if Bit_column.literals first run then
          List.length (literal_rows first run (List.filter_map Fun.id beside))
        else 1
      in
      { test; prefix = prefix makes beside; branches = cases + 1 }

(* [choose cx columns rows first] is the test to make, one that the first
   row makes: by [cx.env.choice], the leftmost, or the one with the
   longest prefix, then the fewest branches, then the leftmost.  Weighing
   a test walks the rows once and sorts those that make it, so weighing
   every column the first row tests costs the matrix's cells, already
   counted, times the logarithm of its rows. *)
let choose cx columns rows first =
  (* [better a b]: test [a] beats [b], which lies left of it. *)
  let better a b =
    if not (Int.equal a.prefix b.prefix) then a.prefix > b.prefix
    else a.branches < b.branches
  in
  match (cx.env.choice, candidates cx columns rows first) with
  | _, [] -> Internal_error.at cx.at "a switch for a row that tests nothing"
  | Leftmost, test :: _ -> test
  | Heuristic, [ test ] -> test
  | Heuristic, test :: rest ->
      let weigh = weigh cx columns rows (rows_beside cx columns rows first) in
      let best =
        List.fold_left
          (fun best test ->
            let weight = weigh test in
            if better weight best then weight else best)
          (weigh test) rest
      in
      best.test

(* Specialized rows *)

(* [specialize cx index ~fields ~payload row] is [row] with its cell at
   [index] replaced by the cells of its [payload] patterns at the new
   columns [fields]. *)
let specialize cx index ~fields ~payload row =
  let bound, inner =
    cells_of cx row.bound fields (payload (cell_at cx index row))
  in
  let cells = replace cx index row.cells inner in
  spend cx (row_work cells);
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
    | Pat_wildcard | Pat_constant _ | Pat_length _ -> bound
    | Pat_bits bits -> List.rev_append (Core_ir.bound_by_bits bits) bound
    | Pat_constructor { payload; _ } -> List.fold_left walk bound payload
    | Pat_bind { var; pattern } -> walk (var :: bound) pattern
  in
  List.rev (List.fold_left walk [] patterns)

(* The variables [block] reads and does not define. *)
let block_reads block =
  let defined =
    List.concat_map (fun (b : Core_ir.binding) -> b.defined) (Core_tree.bindings block)
  in
  let reads =
    List.fold_left
      (fun reads (operand, _) -> operand_reads operand reads)
      Var_set.empty (Core_tree.uses block)
  in
  Var_set.diff reads (Var_set.of_list defined)

(* The leaves [guard] gives its rule's block, which its join point takes
   after the variables the patterns bind. *)
let given_by (guard : Core_ir.guard option) =
  Option.fold ~none:[] ~some:(fun (guard : Core_ir.guard) -> guard.gives) guard

let case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

(* [compile cx columns rows] is the tree that selects the first of [rows]
   matching the values of [columns], with the variables it reads. *)
let rec compile cx columns rows : built =
  match rows with
  | [] -> Internal_error.at cx.at "a match whose rules miss a value"
  | first :: rest when not (Array.exists tests first.cells) -> (
      match first.guard with
      | None -> matched cx columns first
      | Some guard ->
          with_values cx columns ~rows:(live rows) first (block_reads guard.test)
            (fun columns first ->
              guarded cx columns first guard rest))
  | first :: _ -> (
      match choose cx columns rows first with
      | Length_of (index, bound) -> length_test cx columns rows index bound
      | Switch_on index -> switch cx columns rows index
      | Contents_of (index, bits, run) -> contents_test cx columns rows first index bits run)

(* The jump to the rule of [first], which nothing can reject now, once the
   path has every value its join point takes. *)
and matched cx columns first =
  with_values cx columns ~rows:[ first ] first
    (Var_set.of_list first.parameters)
    (fun _ first -> jump cx first)

(* [guarded cx columns first guard rest]: [first] matches unless its
   [guard] is false, and then the rows after it are tried on what the
   tree knows here, testing nothing again.  The jump passes [first]'s
   join point the leaves the copy gives, in scope where it passed. *)
and guarded cx columns first guard rest : built =
  let guard, bound, guard_reads = guard_copy cx first.bound guard in
  let pass = matched cx columns { first with bound } in
  let fail = compile cx columns rest in
  let given = Var_set.of_list guard.Core_ir.gives in
  {
    tree = Guard { guard; pass = pass.tree; fail = fail.tree };
    reads =
      Var_set.union guard_reads
        (Var_set.union (Var_set.diff pass.reads given) fail.reads);
  }

(* [length_test cx columns rows index bound]: the first row's length
   pattern [bound] on column [index], a view's length, as a two-way test.
   Each outcome adds what it establishes to the column, and every row's
   length pattern there is decided again by arithmetic over the lengths
   its subject's type admits: dropped where every such length passes it,
   the row removed where none does, kept where both remain.  So a path
   never compares the length with a pattern its comparisons decided, and
   no path is left that no subject takes, which the match check, reading
   the length exactly, also leaves none of. *)
and length_test cx columns rows index bound : built =
  let column = column_at cx index columns in
  let integer =
    match operand_leaf column.operand with
    | Integer integer -> integer
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
    | Function _ ->
        Internal_error.at cx.at "a length pattern on a leaf of other than an integer type"
  in
  let compared operation length : Core_ir.computation =
    Operation
      {
        operation;
        at = Integer integer;
        left = column.operand;
        right = Constant (Integer { integer; value = Exact.of_int length });
      }
  in
  let computation =
    match bound with
    | Exactly length -> compared (Equality Equal_to) length
    | At_least length -> compared (Ordering Greater_or_equal) length
  in
  let matched = Core_name.var cx.env.names "matched" Bool cx.at in
  let test : Core_ir.block =
    {
      bindings = [ { defined = [ matched ]; computation; span = cx.at } ];
      result = [ Var matched ];
    }
  in
  spend cx 3;
  let outcome lengths =
    let columns = Array.copy columns in
    columns.(index) <- { column with lengths };
    (* Finding the admitted lengths walks the excluded ones once. *)
    spend cx (Int_set.cardinal lengths.excluded + 1);
    let by_type = admitted_by_type lengths in
    compile cx columns (List.filter_map (decided cx index lengths by_type) rows)
  in
  let pass = outcome (passed bound column.lengths) in
  let fail = outcome (failed bound column.lengths) in
  {
    tree = Test { test; pass = pass.tree; fail = fail.tree };
    reads = operand_reads column.operand (Var_set.union pass.reads fail.reads);
  }

(* [decided cx index lengths by_type row] is [row] where the path's
   [lengths] of column [index] decide its cell there: without the cell's
   test where it holds, none where it fails, unchanged where it is open
   or tests nothing.  Each row decided counts one toward the match's
   work, as each row a switch carries does. *)
and decided cx index lengths by_type row =
  spend cx 1;
  match cell_at cx index row with
  | Any -> Some row
  | Length { bound; subject } -> (
      match decide subject bound lengths by_type with
      | Holds ->
          let cells = Array.copy row.cells in
          cells.(index) <- Any;
          spend cx (row_work cells);
          Some { row with cells }
      | Fails -> None
      | Open -> Some row)
  | Bits bits -> (
      let subject = (Bit_column.pattern bits).subject in
      let verdict bound = decide subject bound lengths by_type in
      match Option.map verdict (Bit_column.length bits) with
      | Some Holds -> Some (with_bits cx index row (Bit_column.length_passed bits))
      | Some Fails -> None
      | Some Open | None -> Some row)
  | Scalar _ | Built _ ->
      Internal_error.at cx.at "a view's length tested as a constant"

(* [row] with [bits] at column [index]. *)
and with_bits cx index row bits =
  let cells = Array.copy row.cells in
  cells.(index) <- Bits bits;
  spend cx (row_work cells);
  { row with cells }

(* Steps: what a view's fields give, each computed once on a path *)

(* [step cx name leaf compute next]: [compute] in a step that gives its
   value to [next]; no step where it is an operand already. *)
and step cx name leaf compute next : built =
  let code = Bit_code.unchecked cx.env.names in
  let step = Bit_code.block (fun builder -> [ compute code builder ]) in
  match (step.bindings, step.result) with
  | [], [ value ] -> next value
  | _ :: _, _ | [], ([] | _ :: _ :: _) ->
      spend cx (List.length step.bindings);
      let given = Core_name.var cx.env.names name leaf cx.at in
      let next = next (Core_ir.Var given) in
      {
        tree = Step { step; gives = [ given ]; next = next.tree };
        reads = Var_set.union (block_reads step) (Var_set.remove given next.reads);
      }

(* [with_window cx columns ~rows first index bits j next]: [next] once the
   window that holds field [j] of [bits], [first]'s at column [index], is
   loaded, for the fields that [rows] give a value too. *)
and with_window cx columns ~rows first index bits j next =
  let column = column_at cx index columns in
  match Bit_column.held column.view bits j with
  | Some window -> next columns window
  | None -> (
      let pattern = Bit_column.pattern bits in
      let holds ({ window; start = _ } : Bit_column.planned) =
        List.mem_assoc j window.fields
      in
      let planned =
        Bit_column.plan column.view bits (bits_at cx index rows)
      in
      match List.find_opt holds planned with
      | None -> Internal_error.at pattern.span "a field read before it is present"
      | Some ({ window = { width; fields = _ }; start } as planned) ->
          let at = Core_ir.window_integer width in
          let load code builder =
            (Bit_code.load_window code builder pattern.span
               ~owner:(resolved first pattern.owner)
               ~offset:(resolved first pattern.offset)
               ~width
               { anchor = None; delta = start })
              .value
          in
          step cx "window" (Integer at) load (fun value ->
              let reads, window =
                Bit_column.load column.view bits planned { value; at; window_width = width }
              in
              next (with_reads columns index reads) window))

(* [columns] with [view], what the path has read, at column [index]. *)
and with_reads columns index view =
  let columns = Array.copy columns in
  columns.(index) <- { (columns.(index)) with view };
  columns

(* What [operand], read by a pattern of [row]'s rule, stands for. *)
and resolved row (operand : Core_ir.operand) =
  match operand with
  | Var var -> Option.value (Var_map.find_opt var row.bound) ~default:operand
  | Constant _ -> operand

(* [with_field cx columns ~rows first index bits j next]: [next] with the
   value of integer field [j], cut from its window. *)
and with_field cx columns ~rows first index bits j next =
  with_window cx columns ~rows first index bits j (fun columns window ->
      let reads = (column_at cx index columns).view in
      match Bit_column.cut reads bits j with
      | Some value -> next columns value
      | None ->
          let field, distance = Bit_column.member window bits j in
          let span = field.written.term_span in
          let signed, width, endian = Bit_code.integer_format span field in
          let cut code builder =
            Bit_code.cut_field code builder span (Bit_column.loaded window) ~distance ~width
              ~signed ~endian
          in
          let leaf : Core_type.leaf =
            Integer (Bit_layout_check.field_integer ~signed ~width)
          in
          step cx "field" leaf cut (fun value ->
              next (with_reads columns index (Bit_column.with_cut reads bits j value)) value))

(* [with_values cx columns ~rows first vars next]: [next] with each of
   [vars] that a bit pattern of [first] binds bound in it. *)
and with_values cx columns ~rows first vars next =
  let unbound index = function
    | Bits bits ->
        Bit_column.bindings bits
        |> List.filter (fun (var, _) ->
               Var_set.mem var vars && not (Var_map.mem var first.bound))
        |> List.map (fun binding -> (index, bits, binding))
    | Any | Scalar _ | Built _ | Length _ -> []
  in
  let rec each unbound columns first =
    match unbound with
    | [] -> next columns first
    | (index, bits, (var, binding)) :: rest ->
        with_binding cx columns ~rows first index bits binding (fun columns value ->
            each rest columns { first with bound = Var_map.add var value first.bound })
  in
  each (List.concat (List.mapi unbound (Array.to_list first.cells))) columns first

(* [with_binding cx columns ~rows first index bits binding next]: [next]
   with what [binding] of [bits] is. *)
and with_binding cx columns ~rows first index bits (binding : Bit_column.binding) next =
  let reads = (column_at cx index columns).view in
  let pattern = Bit_column.pattern bits in
  let position name known compute with_ at =
    match known reads at with
    | Some value -> next columns value
    | None ->
        let compute code builder =
          compute code builder { Bit_code.anchor = None; delta = at }
        in
        step cx name (Integer I32) compute (fun value ->
            next (with_reads columns index (with_ reads at value)) value)
  in
  match binding with
  | Field j -> with_field cx columns ~rows first index bits j next
  | Constant_length length -> next columns (Bit_code.int_constant I32 length)
  | Offset at ->
      position "offset" Bit_column.offset
        (fun code builder place ->
          Bit_code.owner_offset code builder pattern.span
            ~offset:(resolved first pattern.offset) place)
        Bit_column.with_offset at
  | Rest_from at ->
      position "rest" Bit_column.rest
        (fun code builder place ->
          Bit_code.rest_length code builder pattern.span
            ~length:(resolved first pattern.length) place)
        Bit_column.with_rest at

(* [contents_test cx columns rows first index bits run]: the first row's
   [run] of literal and pin fields, on the window that holds it.  Literals
   are a switch, on the value of a field alone in its run and on the bits
   of a longer one; with a pin it is a two-way test. *)
and contents_test cx columns rows first index bits run =
  let j = Bit_column.first_field run in
  let rows_live = live rows in
  if not (Bit_column.literals bits run) then
    with_window cx columns ~rows:rows_live first index bits j (fun columns window ->
        contents_compared cx columns rows first index bits run window)
  else if Bit_column.is_single run then
    with_field cx columns ~rows:rows_live first index bits j (fun columns value ->
        contents_switch cx columns rows index bits run value)
  else
    with_window cx columns ~rows:rows_live first index bits j (fun columns window ->
        let loaded = Bit_column.loaded window in
        let members = Bit_column.members window bits run in
        step cx "run" (Integer loaded.at)
          (fun code builder -> Bit_code.run_bits code builder loaded members)
          (fun value -> contents_switch cx columns rows index bits run value))

(* The rows left at column [index] where a run of [bits], the first row's
   there, gave [outcome]. *)
and contents_decided cx index bits outcome rows =
  let decided row =
    match cell_at cx index row with
    | Any -> Some row
    | Bits own ->
        spend cx 1;
        Option.map (with_bits cx index row) (Bit_column.decided ~first:bits outcome own)
    | Scalar _ | Built _ | Length _ ->
        Internal_error.at cx.at "a view's length tested as a constant"
  in
  List.filter_map decided rows

(* [contents_compared cx columns rows first index bits run window]: the
   two-way test that [window] holds what [run] requires. *)
and contents_compared cx columns rows first index bits run window =
  let members =
    Bit_column.members window bits run
    |> List.map (fun ((field : Bit_code.field), distance) ->
           let named : Core_ir.bit_field =
             match field.named with
             | Pinned pin -> Pinned (resolved first pin)
             | (No_leaf | Value _ | View _) as named -> named
           in
           ({ field with named }, distance))
  in
  let code =
    Bit_code.guarding cx.env.names
      { leaves = [ Bool ]; failed = (fun _ -> [ Constant (Bool false) ]) }
  in
  let test =
    Bit_code.block (fun builder ->
        Bit_code.compare_run code builder (Bit_column.loaded window) members (fun equal _ ->
            [ equal ]))
  in
  spend cx (List.length (Core_tree.bindings test));
  let contents = Bit_column.contents bits run in
  let subtree_after outcome =
    compile cx columns (contents_decided cx index bits outcome rows)
  in
  let pass = subtree_after (Bit_column.Holds contents) in
  let fail = subtree_after (Bit_column.Holds_none [ contents ]) in
  {
    tree =
      Test
        { test = block cx.env ~budget:(Some cx.budget) test; pass = pass.tree; fail = fail.tree };
    reads = Var_set.union (block_reads test) (Var_set.union pass.reads fail.reads);
  }

(* [contents_switch cx columns rows index bits run value]: a switch on
   [value], what the subject holds at [run], with a case for each value
   that literals of the rows make there, and a default for the rest. *)
and contents_switch cx columns rows index bits run value =
  let integer =
    match operand_leaf value with
    | Integer integer -> integer
    | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
    | Writer | Function _ ->
        Internal_error.at cx.at "a field of other than an integer type"
  in
  let others = List.map (Bit_column.beside ~first:bits) (bits_at cx index rows) in
  let named = literal_rows bits run others in
  let subtree_after outcome =
    compile cx columns (contents_decided cx index bits outcome rows)
  in
  let case (literal, own) =
    let subtree = subtree_after (Bit_column.Holds (Bit_column.contents own run)) in
    {
      case =
        Core_ir.Value_case { value = Integer { integer; value = literal }; tree = subtree.tree };
      case_reads = subtree.reads;
    }
  in
  let cases = List.map case named in
  let heads =
    List.map (fun (value, _) -> Scalar_head (Integer { integer; value })) named
  in
  let reads =
    List.fold_left
      (fun reads case -> Var_set.union reads case.case_reads)
      (operand_reads value Var_set.empty) cases
  in
  let cases = List.map (fun case -> case.case) cases in
  if every_value (operand_leaf value) heads then
    { tree = last_case_default cx value cases; reads }
  else
    let failed = List.map (fun (_, own) -> Bit_column.contents own run) named in
    let default = subtree_after (Bit_column.Holds_none failed) in
    {
      tree = Switch { subject = value; cases; default = Some default.tree };
      reads = Var_set.union reads default.reads;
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
  let subject = (column_at cx index columns).operand in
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
        | Any | Scalar _ | Length _ | Bits _ ->
            List.map (fun _ -> Core_ir.Pat_wildcard) fields
      in
      let field_operands = List.map (fun var -> new_column (Core_ir.Var var)) fields in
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

(* [guard_copy cx bound guard] is a copy of [guard], a rule's guard whose
   own matches are not compiled yet, with the variables its rule binds
   replaced by the operands [bound] gives them and every variable it
   defines or gives new, as is every region it opens; [bound] with each
   leaf [guard] gives bound to the copy's, for the jump where it passes;
   and the variables the copy reads of what the tree binds.  Each binding,
   operand, pattern node and given leaf copied counts one toward the
   match's work, and the copy's own matches are compiled against that
   work too, so the copies on every path, nested ones included, stay
   under one limit. *)
and guard_copy cx bound ({ test; gives } : Core_ir.guard) =
  let copy_reads = ref Var_set.empty in
  let free var : Core_ir.operand =
    match Var_map.find_opt var bound with
    | Some operand ->
        copy_reads := operand_reads operand !copy_reads;
        operand
    | None -> Var var
  in
  let copied = Core_ir.copy_block cx.env.names test ~free ~step:(fun () -> spend cx 1) in
  let copy var =
    spend cx 1;
    Core_name.var cx.env.names (Core_name.var_name var) (Core_name.var_type var)
      (Core_name.var_span var)
  in
  let copies = List.map copy gives in
  let bound =
    List.fold_left2
      (fun bound var copy -> Var_map.add var (Core_ir.Var copy) bound)
      bound gives copies
  in
  ( { Core_ir.test = block cx.env ~budget:(Some cx.budget) copied; gives = copies },
    bound,
    !copy_reads )

(* The program *)

(* [block env ~budget body] is [body] with each of its matches compiled,
   against [budget] when it is given (a guard copy's matches count toward
   the match that copies it), and otherwise each against work of its
   own. *)
and block env ~budget (body : Core_ir.block) : Core_ir.block =
  { body with bindings = bindings env ~budget body.bindings }

and bindings env ~budget bindings = List.map (binding env ~budget) bindings

and binding env ~budget (binding : Core_ir.binding) : Core_ir.binding =
  match binding.computation with
  | Match { subjects; rules } ->
      {
        binding with
        computation = decision env ~budget binding.span subjects rules;
      }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
  | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ | Decide _ | Region_block _ ->
      { binding with computation = Core_ir.map_sub_blocks (bindings env ~budget) binding.computation }

(* [decision env ~budget span subjects rules]: a rule's block holds no part
   of its match's tree, so its own matches are compiled first, once.  A
   match inside a guard copy counts toward [budget], the copying match's,
   and its rules take what they do of their bit patterns already, as that
   guard was made.  Any other match has a count of its own.  With the
   switch on, the tree is built with each rule making its own tests, as the
   off switch builds it, and then again from the rules as they were with
   the tests shared, against [max_growth] times the work the first took and
   never more than the limit: the shared tree is taken where it stays
   within that, the first where it does not.  Where the first passes the
   limit there is no tree to grow from, and the limit alone holds the
   shared one.  So the limit refuses no match with the switch on that it
   admits with it off.  A match no rule of which has a bit pattern, or a
   guard that may match bits, has one tree, built once. *)
and decision env ~budget span subjects rules : Core_ir.computation =
  let blocks = List.map (fun (rule : Core_ir.rule) -> block env ~budget rule.body) rules in
  match budget with
  | Some budget ->
      let compiled (rule : Core_ir.rule) body = { rule with body } in
      selection { env; at = span; budget } subjects (List.map2 compiled rules blocks)
  | None -> (
      let within limit taken =
        let budget = { owner = span; limit; spent = 0 } in
        let compiled rule body = Bit_rule.rule env.names taken rule ~body in
        let tree =
          selection { env; at = span; budget } subjects (List.map2 compiled rules blocks)
        in
        (tree, budget.spent)
      in
      let may_share (rule : Core_ir.rule) =
        Option.is_some rule.guard || not (List.is_empty (Core_tree.bit_patterns rule.patterns))
      in
      let sharing = env.bit_tests = Shared && List.exists may_share rules in
      match within env.limit Every_field with
      | own, _ when not sharing -> own
      | own, work -> (
          match within (Int.min env.limit (max_growth * work)) Late_fields with
          | shared, _ -> shared
          | exception Too_large _ -> own)
      | exception Too_large _ when sharing -> fst (within env.limit Late_fields))

(* [selection cx subjects rules]: [rules], whose blocks hold no match,
   become join points, and the tree compiles the matrix of their patterns,
   each guard copied where the tree tries it. *)
and selection cx subjects rules : Core_ir.computation =
  let joins =
    List.map
      (fun (rule : Core_ir.rule) : Core_ir.join ->
        {
          join_parameters = bound_by rule.patterns @ given_by rule.guard;
          join_body = rule.body;
        })
      rules
  in
  let rows =
    List.mapi
      (fun index ((rule : Core_ir.rule), (join : Core_ir.join)) ->
        make_row cx ~rule:index ~parameters:join.join_parameters
          ~guard:rule.guard
          (List.map new_column subjects)
          rule.patterns)
      (List.combine rules joins)
  in
  let columns = Array.of_list (List.map new_column subjects) in
  Decide { joins; tree = (compile cx columns rows).tree }

let func env (func : Core_ir.func) =
  Core_ir.updated func ~bindings:(bindings env ~budget:None func.body.bindings)

let program names choice bit_tests ~limit checked =
  let program = Core_check.program checked in
  let datatypes =
    List.fold_left
      (fun datatypes (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared
          (Array.of_list declaration.constructors)
          datatypes)
      Datatype_map.empty program.datatypes
  in
  let env = { names; choice; bit_tests; limit; datatypes } in
  match List.map (func env) program.functions with
  | functions -> Ok { program with functions }
  | exception Too_large span -> Error { span; limit }
