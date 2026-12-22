(* Bit_column: the rows' bit patterns over one view, and what a path has
   read of the view.

   A window keeps the pattern it was loaded for: a field of another row is
   in it where the two patterns agree on every field up to that one.  A
   pattern's fields are indexed from 0 in field order, as Bit_test and
   Bit_windows number them. *)

module Int_map = Map.Make (Int)
module Int_set = Set.Make (Int)

(* [starts.(j)] is where field [j] starts, for each of the [static] first
   fields and the one after them; [undecided] holds literal and pin
   fields. *)
type cell = {
  bits : Core_ir.bit_pattern;
  test : Bit_test.t;
  fields : Bit_code.field array;
  static : int;
  starts : int array;
  length : Core_ir.length_bound option;
  undecided : Int_set.t;
}

let pattern cell = cell.bits

let static_width (bits : Core_ir.bit_pattern) j =
  match Bit_layout_check.static_width bits.layout.schedule j with
  | Some width -> width
  | None -> Internal_error.at bits.span "a field at a constant position of no constant width"

let cell (bits : Core_ir.bit_pattern) =
  let test = Bit_test.read bits.layout in
  let static = Bit_test.static_fields test in
  let fields =
    Array.of_list
      (List.map2
         (fun written named : Bit_code.field -> { written; named })
         bits.layout.fields bits.fields)
  in
  let starts = Array.make (static + 1) 0 in
  for j = 0 to static - 1 do
    starts.(j + 1) <- starts.(j) + static_width bits j
  done;
  let length : Core_ir.length_bound option =
    match Bit_test.lengths test with
    | Exactly length -> Some (Exactly length)
    | At_least 0 -> None
    | At_least length -> Some (At_least length)
  in
  let undecided =
    List.init static Fun.id
    |> List.filter (fun j -> Bit_code.is_content fields.(j))
    |> Int_set.of_list
  in
  { bits; test; fields; static; starts; length; undecided }

let fields cell = Array.length cell.fields

let undecided cell =
  Int_set.cardinal cell.undecided + Option.fold ~none:0 ~some:(fun _ -> 1) cell.length

let tests cell = Option.is_some cell.length || not (Int_set.is_empty cell.undecided)
let length cell = cell.length
let length_passed cell = { cell with length = None }

(* What a path has read *)

(* [window] was loaded for the pattern [read_for] and cut into [cuts]. *)
type window = {
  read_for : Bit_test.t;
  loaded : Bit_code.loaded;
  distances : int Int_map.t;
  cuts : Core_ir.operand Int_map.t;
}

type reads = {
  windows : window list;
  offsets : Core_ir.operand Int_map.t;
  rests : Core_ir.operand Int_map.t;
}

let nothing_read = { windows = []; offsets = Int_map.empty; rests = Int_map.empty }
let loaded window = window.loaded

let holds window cell j =
  Int_map.mem j window.distances && Bit_test.shared_fields window.read_for cell.test > j

let held reads cell j = List.find_opt (fun window -> holds window cell j) reads.windows

(* The windows of [reads], each with the fields it holds for [cell].  The
   windows loaded for one pattern share one comparison of it with
   [cell]'s. *)
let all_held reads cell =
  let holding (known, windows) window =
    let known =
      if List.mem_assq window.read_for known then known
      else (window.read_for, Bit_test.shared_fields window.read_for cell.test) :: known
    in
    let shared = List.assq window.read_for known in
    let held = List.filter (fun (j, _) -> j < shared) (Int_map.bindings window.distances) in
    (known, List.map fst held :: windows)
  in
  List.rev (snd (List.fold_left holding ([], []) reads.windows))

type planned = { start : int; window : Bit_windows.t }

(* Whether [cell] gives field [j] a value: tests its content or binds it. *)
let gives_value cell j =
  Bit_code.is_content cell.fields.(j)
  ||
  match cell.fields.(j).named with
  | Value _ -> true
  | No_leaf | View _ | Pinned _ -> false

let plan reads first rows =
  if Option.is_some first.length then
    Internal_error.at first.bits.span "a window planned before the view is long enough";
  let sharing = List.map (fun row -> (row, Bit_test.shared_fields first.test row.test)) rows in
  let held = Int_set.of_list (List.concat (all_held reads first)) in
  let has_value j =
    j < first.static
    && (not (Int_set.mem j held))
    && (gives_value first j
       || List.exists (fun (row, shared) -> shared > j && gives_value row j) sharing)
  in
  let planned (window : Bit_windows.t) =
    match window.fields with
    | (j, _) :: _ -> { start = first.starts.(j); window }
    | [] -> Internal_error.at first.bits.span "a window of no field"
  in
  List.map planned (Bit_windows.divide first.bits.layout ~has_value)

let load reads cell { start = _; window } loaded =
  let window =
    {
      read_for = cell.test;
      loaded;
      distances = Int_map.of_list window.fields;
      cuts = Int_map.empty;
    }
  in
  ({ reads with windows = window :: reads.windows }, window)

let cut reads cell j =
  Option.bind (held reads cell j) (fun window -> Int_map.find_opt j window.cuts)

let with_cut reads cell j value =
  let cut_from window =
    if holds window cell j then { window with cuts = Int_map.add j value window.cuts }
    else window
  in
  { reads with windows = List.map cut_from reads.windows }

let offset reads at = Int_map.find_opt at reads.offsets
let with_offset reads at value = { reads with offsets = Int_map.add at value reads.offsets }
let rest reads at = Int_map.find_opt at reads.rests
let with_rest reads at value = { reads with rests = Int_map.add at value reads.rests }

(* Values a row binds *)

type binding = Field of int | Offset of int | Constant_length of int | Rest_from of int

let bindings cell =
  let field j ({ named; _ } : Bit_code.field) =
    match named with
    | No_leaf | Pinned _ -> []
    | Value var -> [ (var, Field j) ]
    | View { offset; length } ->
        let bound to_ = Option.fold ~none:[] ~some:(fun var -> [ (var, to_) ]) in
        let length_is =
          if j < cell.static then Constant_length (static_width cell.bits j)
          else Rest_from cell.starts.(j)
        in
        bound (Offset cell.starts.(j)) offset @ bound length_is length
  in
  List.concat (List.mapi field (Array.to_list cell.fields))

(* Tests of contents *)

type run = int list

let first_field = function
  | j :: _ -> j
  | [] -> Internal_error.unlocated "a run of no field"

let is_single = function [ _ ] -> true | [] | _ :: _ :: _ -> false

(* The groups of consecutive numbers of [fields], which ascend. *)
let adjacent fields =
  List.fold_right
    (fun j runs ->
      match runs with
      | (next :: _ as run) :: rest when next = j + 1 -> (j :: run) :: rest
      | _ :: _ | [] -> [ j ] :: runs)
    fields []

let runs reads first rows =
  let undecided j = Int_set.mem j first.undecided in
  let of_planned { start = _; window } =
    adjacent (List.filter undecided (List.map fst window.Bit_windows.fields))
  in
  let planned =
    if Option.is_none first.length then plan reads first rows else []
  in
  let of_loaded fields = adjacent (List.filter undecided fields) in
  List.concat_map of_loaded (all_held reads first) @ List.concat_map of_planned planned
  |> List.sort (fun a b -> Int.compare (first_field a) (first_field b))

let member window cell j =
  match Int_map.find_opt j window.distances with
  | Some distance -> (cell.fields.(j), distance)
  | None -> Internal_error.at cell.bits.span "a field read in a window without it"

let members window cell run = List.map (member window cell) run

let literal_value cell run =
  match run with
  | [ j ] -> Bit_code.literal_value cell.fields.(j)
  | [] | _ :: _ :: _ ->
      let start = cell.starts.(first_field run) in
      Bit_code.literal_run (List.map (fun j -> (cell.fields.(j), cell.starts.(j) - start)) run)

type contents = (int * Bit_test.content) list

let content cell j =
  match Bit_test.content cell.test j with
  | Some content -> content
  | None -> Internal_error.at cell.bits.span "a tested field of no content"

let contents cell run = List.map (fun j -> (j, content cell j)) run
let literals cell run = List.for_all (fun j -> Bit_test.is_literal (content cell j)) run

(* Whether [cell], which agrees with a run's row on the first [shared]
   fields, still tests field [j] of the run, and there [agrees]. *)
let still_tests cell ~shared agrees j =
  j < shared && Int_set.mem j cell.undecided && agrees (content cell j)

type beside = { cell : cell; shared : int }

let beside ~first cell = { cell; shared = Bit_test.shared_fields first.test cell.test }

let makes ~first run { cell; shared } =
  let same j content_there =
    Bit_test.same_content (content first j) content_there
  in
  let agrees = if literals first run then fun _ -> Bit_test.is_literal else same in
  List.for_all (fun j -> still_tests cell ~shared (agrees j) j) run

type outcome = Holds of contents | Holds_none of contents list

let decided ~first outcome cell =
  let shared = Bit_test.shared_fields first.test cell.test in
  match outcome with
  | Holds contents ->
      let against decided (j, content) =
        Option.bind decided (fun cell ->
            if still_tests cell ~shared (Bit_test.same_content content) j then
              Some { cell with undecided = Int_set.remove j cell.undecided }
            else if still_tests cell ~shared (Bit_test.excludes content) j then None
            else Some cell)
      in
      List.fold_left against (Some cell) contents
  | Holds_none failed ->
      let required =
        List.for_all (fun (j, content) ->
            still_tests cell ~shared (Bit_test.same_content content) j)
      in
      if List.exists required failed then None else Some cell
