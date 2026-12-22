(* Bit_test: the lengths a bit pattern admits and the tests it makes, read
   from its fields and from the schedule of its checks that typing gave it.

   A field's end is static when every width up to it is: the schedule
   knows those widths.  The fields with a static end are thus the first
   few, and the last of them sets the least length the pattern admits.  A
   test is a check of a field; two patterns make the same test when they
   make that check of that field and agree on the formats of every field
   up to it, written as the patterns have them but for a size's binders,
   named by their field.  So [within] compares the formats of two patterns
   once, up to the first field where they differ, and then looks each test
   up by its field: linear in the two patterns.

   Callers: the match check, and match compilation, which asks of each
   field and each content alone what [within] asks of all of them. *)

type lengths = Exactly of int | At_least of int

(* A size as a test reads it: a name that a binder of the pattern binds,
   by that binder's field; any other name, a constant, by its variable. *)
type size =
  | Literal of Exact.t
  | Field of int
  | Constant of Value_var.t
  | Operation of { operator : Ast.size_operator; left : size; right : size }

type format =
  | Integer of { signed : bool; width : int; endian : Ast.endian }
  | Run of { run : Ast.run; size : size option; max : int option }

type check =
  | Presence
  | Literal_content of { negative : bool; magnitude : Int64.t }
      (** never negative zero *)
  | Pin_content of Value_var.t
  | Size
  | Start
  | End
  | Whole  (** no input is left over after the last field *)

(* [static_fields] is how many of the first fields have a static end;
   [formats] in field order; [checks.(j)] the tests of field [j]; [size]
   the fields, the nodes of their sizes and the tests. *)
type t = {
  lengths : lengths;
  static_fields : int;
  formats : format array;
  checks : check list array;
  size : int;
}

let lengths p = p.lengths

let size p = p.size

let static_fields p = p.static_fields

let tested p = Array.exists (fun checks -> not (List.is_empty checks)) p.checks

let rec equal_size a b =
  match (a, b) with
  | Literal a, Literal b -> Exact.equal a b
  | Field a, Field b -> Int.equal a b
  | Constant a, Constant b -> Value_var.equal a b
  | Operation a, Operation b ->
      a.operator = b.operator && equal_size a.left b.left
      && equal_size a.right b.right
  | (Literal _ | Field _ | Constant _ | Operation _), _ -> false

let equal_format a b =
  match (a, b) with
  | Integer a, Integer b ->
      Bool.equal a.signed b.signed && Int.equal a.width b.width
      && a.endian = b.endian
  | Run a, Run b ->
      a.run = b.run
      && Option.equal equal_size a.size b.size
      && Option.equal Int.equal a.max b.max
  | (Integer _ | Run _), _ -> false

let equal_check a b =
  match (a, b) with
  | Literal_content a, Literal_content b ->
      Bool.equal a.negative b.negative && Int64.equal a.magnitude b.magnitude
  | Pin_content a, Pin_content b -> Value_var.equal a b
  | Presence, Presence | Size, Size | Start, Start | End, End | Whole, Whole
    ->
      true
  | ( ( Presence | Literal_content _ | Pin_content _ | Size | Start | End
      | Whole ),
      _ ) ->
      false

(* How many fields, from the first, [a] and [b] write alike. *)
let shared_fields a b =
  let limit = min (Array.length a.formats) (Array.length b.formats) in
  let rec count j =
    if j < limit && equal_format a.formats.(j) b.formats.(j) then count (j + 1)
    else j
  in
  count 0

type content = check

let content p j =
  List.find_opt
    (function
      | Literal_content _ | Pin_content _ -> true
      | Presence | Size | Start | End | Whole -> false)
    p.checks.(j)

let is_literal = function
  | Literal_content _ -> true
  | Presence | Pin_content _ | Size | Start | End | Whole -> false

let same_content = equal_check

let excludes a b = is_literal a && is_literal b && not (same_content a b)

let within a ~among:b =
  let shared = shared_fields a b in
  let field_within j checks =
    List.for_all
      (fun check ->
        j < shared && List.exists (equal_check check) b.checks.(j))
      checks
  in
  Array.for_all Fun.id (Array.mapi field_within a.checks)

module Var_map = Map.Make (Value_var)

(* The field each binder of [fields] binds, by its variable. *)
let binder_fields (fields : Bit_pattern.field array) =
  let add j map (field : Bit_pattern.field) =
    match field.term with
    | Bit_bind { var; _ } -> Var_map.add var j map
    | Bit_skip | Bit_literal _ | Bit_pin _ -> map
  in
  snd
    (Array.fold_left
       (fun (j, map) field -> (j + 1, add j map field))
       (0, Var_map.empty) fields)

let rec size_key binders : Bit_pattern.size -> size = function
  | Literal value -> Literal value
  | Name var -> (
      match Var_map.find_opt var binders with
      | Some j -> Field j
      | None -> Constant var)
  | Operation { operator; left; right } ->
      Operation
        { operator; left = size_key binders left; right = size_key binders right }

let rec size_nodes = function
  | Literal _ | Field _ | Constant _ -> 1
  | Operation { left; right; _ } -> 1 + size_nodes left + size_nodes right

let format_nodes = function
  | Integer _ | Run { size = None; _ } -> 1
  | Run { size = Some size; _ } -> 1 + size_nodes size

let field_format binders (field : Bit_pattern.field) =
  match field.format with
  | Bit_integer { signed; width; endian } -> Integer { signed; width; endian }
  | Bit_run { run; size = written; max } ->
      Run { run; size = Option.map (size_key binders) written; max }

let content_check (field : Bit_pattern.field) =
  match field.term with
  | Bit_literal { negative; magnitude } ->
      Literal_content
        { negative = negative && not (Int64.equal magnitude 0L); magnitude }
  | Bit_pin var -> Pin_content var
  | Bit_bind _ | Bit_skip ->
      Internal_error.at field.term_span "a content check of a field with no value"

let is_remainder (field : Bit_pattern.field) =
  match field.format with
  | Bit_run { size = None; _ } -> true
  | Bit_run { size = Some _; _ } | Bit_integer _ -> false

(* How many of the first fields have a static end, and the end of the
   last of them, or 0. *)
let static_prefix schedule count =
  let rec go j at =
    match
      if j < count then Bit_layout_check.static_width schedule j else None
    with
    | None -> (j, at)
    | Some width -> go (j + 1) (at + width)
  in
  go 0 0

(* Field [j]'s tests; [end_tested]: its end is neither static nor the
   subject's, so that reaching it is a test; [last]: it is the last
   field. *)
let field_checks schedule field j ~end_tested ~last =
  let own =
    List.filter_map
      (fun ((check : Bit_layout_check.check), (due : Bit_layout_check.due)) ->
        match (check, due) with
        | Presence, _ -> if end_tested then Some Presence else None
        | Content, _ -> Some (content_check field)
        | (Size | Start | End), Static -> None
        | Size, Due_at _ -> Some Size
        | Start, Due_at _ -> Some Start
        | End, Due_at _ -> Some End)
      (Bit_layout_check.checks schedule j)
  in
  if last && end_tested then own @ [ Whole ] else own

let read ({ fields; schedule } : Bit_pattern.t) =
  let fields = Array.of_list fields in
  let count = Array.length fields in
  let static_count, least = static_prefix schedule count in
  let binders = binder_fields fields in
  let formats = Array.map (field_format binders) fields in
  let checks =
    Array.mapi
      (fun j field ->
        let end_tested = j >= static_count && not (is_remainder field) in
        field_checks schedule field j ~end_tested ~last:(j = count - 1))
      fields
  in
  let size =
    Array.fold_left (fun n format -> n + format_nodes format) 0 formats
    + Array.fold_left (fun n checks -> n + List.length checks) 0 checks
  in
  (* A remainder's width is never static, so a pattern admits one length
     exactly when every field's width is static. *)
  let lengths =
    if static_count < count then At_least least else Exactly least
  in
  { lengths; static_fields = static_count; formats; checks; size }
