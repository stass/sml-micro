(* Bit_parse: the walk of a parse form's layout (see the interface).

   One walk takes the fields of an input long enough, [take]; where the
   input ends inside the fields whose places are known, [short] goes on
   from there and visits only the fields that decide between the two
   outcomes left.  Both are in continuation-passing style over subtrees: a
   check is a two-way test, and its failure is the subtree of the outcome
   it means.  Entry point: [tree]. *)

open Bit_fields

type arms = {
  used : bool;
  missing : bool;
  offset : bool;
  reason : (Types.parse_reason -> Core_ir.constant) option;
  given : Core_name.var list;
}

(* The join points of the arms, which lowering gives in this order. *)
let done_join = 0
let need_join = 1
let bad_join = 2

module Int_map = Map.Make (Int)

type cx = {
  names : Core_name.supply;
  subject : subject;
  arms : arms;
}

(* Where the walk stands before it takes a field.

   The fields before [placed] have their places: [starts] holds the start
   of each, and of [placed] itself, which is the known extent.  [widths]
   holds the widths computed at run time.  Those before [present] are known
   to be present.  [end_owed] is the start of the field at which the known
   extent grew, where nothing yet shows that the extent fits [int];
   [longest] is a bound of the extent known before the program runs. *)
type state = {
  walk : walk;
  starts : Bit_code.place Int_map.t;
  widths : Core_ir.operand Int_map.t;
  placed : int;
  present : int;
  longest : int option;
  end_owed : Bit_code.place option;
  loaded : (Bit_windows.t * Bit_code.loaded) option;  (* the last window *)
}

let span cx = cx.subject.pattern.span
let count cx = Array.length cx.subject.fields
let schedule cx = cx.subject.pattern.layout.schedule

let start_of cx state j =
  match Int_map.find_opt j state.starts with
  | Some place -> place
  | None -> Internal_error.at (span cx) "a field taken before it has a place"

let extent cx state = start_of cx state state.placed

(* Outcomes *)

(* Code that makes no check. *)
let plain cx = Bit_code.unchecked cx.names

let passed taken value = if taken then [ value () ] else []

let bad cx (reason : Types.parse_reason) place builder : Core_ir.tree =
  let offset () = Bit_code.int_position (plain cx) builder (span cx) place in
  let reason =
    Option.map (fun constant -> Core_ir.Constant (constant reason)) cx.arms.reason
  in
  Jump { join = bad_join; arguments = passed cx.arms.offset offset @ Option.to_list reason }

(* The known extent less the length, which is less than it. *)
let need cx state builder : Core_ir.tree =
  let bits = plain cx and span = span cx in
  let missing () =
    match (extent cx state, cx.subject.length64) with
    | { anchor = None; delta }, _ ->
        Bit_code.arithmetic bits builder span I32 Subtract
          (Bit_code.int_constant I32 delta)
          cx.subject.pattern.length
    | ({ anchor = Some _; _ } as extent), Some length64 ->
        Bit_code.low_bits bits builder span ~from:I64 ~into:I32
          (Bit_code.arithmetic bits builder span I64 Subtract
             (Bit_code.position bits builder span extent)
             length64)
    | { anchor = Some _; _ }, None ->
        Internal_error.at span "a place computed at run time in a static layout"
  in
  Jump { join = need_join; arguments = passed cx.arms.missing missing }

(* Checks *)

(* Checks whose failure is the outcome [fails] gives. *)
let failing cx fails = Bit_code.testing cx.names ~fails

(* [k builder] where the input reaches [place], and [short builder] where it
   does not. *)
let reaches cx (place : Bit_code.place) ~short k builder =
  let bits = failing cx short and span = span cx in
  let reached =
    match (place, cx.subject.length64) with
    | { anchor = None; delta }, _ ->
        Bit_code.ordering bits builder span I32 Greater_or_equal cx.subject.pattern.length
          (Bit_code.int_constant I32 delta)
    | { anchor = Some _; _ }, Some length64 ->
        Bit_code.ordering bits builder span I64 Less_or_equal
          (Bit_code.position bits builder span place)
          length64
    | { anchor = Some _; _ }, None ->
        Internal_error.at span "a place computed at run time in a static layout"
  in
  Bit_code.check bits builder span reached k

(* [k state builder] where the known extent fits [int]. *)
let fitting cx state k builder =
  match state.end_owed with
  | None -> k state builder
  | Some at ->
      let bits = failing cx (bad cx Length at) and span = span cx in
      Bit_code.check bits builder span
        (Bit_code.ordering bits builder span I64 Less_or_equal
           (Bit_code.position bits builder span (extent cx state))
           (Bit_code.integer_constant I64 (Bit_code.low_ones 31)))
        (k { state with end_owed = None })

let width_of cx state j =
  match (Bit_layout_check.static_width (schedule cx) j, Int_map.find_opt j state.widths) with
  | Some width, _ -> Static_width width
  | None, Some width -> Computed_width width
  | None, None -> Internal_error.at (span cx) "a field's width read before its size"

let greatest_int = (1 lsl 31) - 1

(* [n], where it is an [int]. *)
let int_bound n = if n <= greatest_int then Some n else None

(* The greatest value of [size] that passes the size check, where the
   types of the binders it reads bound it in [int]: known for sums and
   products of values that are never negative. *)
let rec greatest_size cx (size : Bit_pattern.size) =
  match size with
  | Literal n when Exact.compare n Exact.zero >= 0 ->
      Option.bind (Exact.to_small_int n) int_bound
  | Literal _ -> None
  | Name var -> (
      let binds (field : Bit_code.field) =
        match (field.written.term, field.written.format) with
        | Bit_bind { var = bound; ty = _ }, Bit_integer { signed = false; width; endian = _ }
          when Value_var.equal bound var && width < 32 ->
            Some ((1 lsl width) - 1)
        | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_integer _ | Bit_run _) -> None
      in
      List.find_map binds (Array.to_list cx.subject.fields))
  | Operation { operator = (Size_add | Size_mul) as operator; left; right } -> (
      match (greatest_size cx left, greatest_size cx right) with
      | Some left, Some right ->
          int_bound (if operator = Size_add then left + right else left * right)
      | (Some _ | None), (Some _ | None) -> None)
  | Operation { operator = Size_sub | Size_div | Size_mod; _ } -> None

(* The greatest width in bits of field [j]. *)
let greatest_width cx j =
  match (Bit_layout_check.static_width (schedule cx) j, cx.subject.fields.(j).written.format) with
  | Some width, _ -> Some width
  | None, Bit_run { run; size = Some size; max } ->
      let count = match max with Some _ -> max | None -> greatest_size cx size in
      Option.map (( * ) (match run with Bytes_run -> 8 | Bits_run | Pad_run -> 1)) count
  | None, (Bit_run { size = None; _ } | Bit_integer _) -> None

(* A place as many bits into a byte as field [j]'s start: the widths of
   the fields before it but [bytes] fields, which hold whole bytes and
   whose sizes may not be known yet. *)
let phase cx state j bits builder =
  let moved place i =
    match cx.subject.fields.(i).written.format with
    | Bit_run { run = Bytes_run; _ } -> place
    | Bit_run { run = Bits_run | Pad_run; _ } | Bit_integer _ ->
        after bits builder cx.subject place (width_of cx state i)
  in
  List.fold_left moved { Bit_code.anchor = None; delta = 0 } (List.init j Fun.id)

(* The size, start and end checks that fall due at a field. *)
let later_checks cx d =
  List.filter
    (fun (_, (check : Bit_layout_check.check)) ->
      match check with Size | Start | End -> true | Presence | Content -> false)
    (Bit_layout_check.due_at (schedule cx) d)

(* [k state builder] once the checks due at field [d], just taken, have
   passed, but for the last of them where it is that the known extent fits
   [int] ([end_owed]).  Of ends with no start check between them only the
   greatest, the last, is compared, since each failure would be the same
   outcome. *)
let due cx state d k builder =
  let at = start_of cx state d in
  let rec make state (checks : (int * Bit_layout_check.check) list) builder =
    match checks with
    | [] -> k state builder
    | (j, Size) :: rest ->
        computed_width (failing cx (bad cx Length at)) cx.subject state.walk j
          (fun width -> make { state with widths = Int_map.add j width state.widths } rest)
          builder
    | (j, Start) :: rest ->
        fitting cx state
          (fun state builder ->
            let bits = failing cx (bad cx Alignment at) in
            aligned bits cx.subject (phase cx state j bits builder) (make state rest) builder)
          builder
    | (j, End) :: rest ->
        if j <> state.placed then Internal_error.at (span cx) "fields placed out of order";
        let end_ =
          after (plain cx) builder cx.subject (extent cx state) (width_of cx state j)
        in
        let longest =
          match (state.longest, greatest_width cx j) with
          | Some before, Some width -> int_bound (before + width)
          | (Some _ | None), (Some _ | None) -> None
        in
        make
          { state with
            placed = j + 1;
            starts = Int_map.add (j + 1) end_ state.starts;
            longest;
            end_owed = (if Option.is_none longest then Some at else None) }
          rest builder
    | (_, (Presence | Content)) :: _ ->
        Internal_error.at (span cx) "a field's own check out of turn"
  in
  make state (later_checks cx d) builder

(* [k builder] where the adjacent literal and pin fields [run] of [loaded]
   hold what they require, and [fails builder] where one does not. *)
let run_matches cx loaded run ~fails k builder =
  let fields = List.map (fun (j, distance) -> (cx.subject.fields.(j), distance)) run in
  let checks = failing cx fails in
  Bit_code.compare_run checks builder loaded fields (fun equal builder ->
      Bit_code.check checks builder (span cx) equal k)

(* Whether every value of the type of field [j]'s pin is one of the field:
   where it is not, the comparison tests that first. *)
let whole_pin cx j =
  let field = cx.subject.fields.(j) in
  match field.written.term with
  | Bit_pin _ ->
      let signed, width, _ = Bit_code.integer_format field.written.term_span field in
      (Types.integer_form (Bit_layout_check.field_integer ~signed ~width)).bits = width
  | Bit_literal _ | Bit_bind _ | Bit_skip -> true

(* The fields of a window's [members] compared as one with the literal or
   pin field [first]: those after it with nothing between them, up to a
   pin whose value must be tested apart.  So a comparison of several has
   one way to fail, and what follows from it is there once. *)
let run_from cx ((j, _) as first) members =
  if not (whole_pin cx j) then [ first ]
  else
    let rec whole members =
      match members with
      | ((j, _) as member) :: rest when whole_pin cx j -> member :: whole rest
      | _ :: _ | [] -> []
    in
    first :: whole (fst (run_after cx.subject j members))

(* The outcome where the literal and pin fields [run] do not all hold what
   they require: that of the first that does not. *)
let rec blame cx state loaded run builder =
  match run with
  | [] -> Internal_error.at (span cx) "a run of no field"
  | [ (j, _) ] -> bad cx Literal (start_of cx state j) builder
  | ((j, _) as first) :: rest ->
      run_matches cx loaded [ first ]
        ~fails:(bad cx Literal (start_of cx state j))
        (blame cx state loaded rest) builder

(* An input that ends inside the known extent *)

(* Whether a check beyond its presence is made at field [j]. *)
let decides cx j =
  Bit_code.is_content cx.subject.fields.(j) || not (List.is_empty (later_checks cx j))

(* Whether field [j] has a value that a size reads and the walk has not. *)
let awaited cx state j =
  match cx.subject.fields.(j).written.term with
  | Bit_bind { var; ty = _ } ->
      read_by_size cx.subject.pattern.layout var && not (Source_map.mem var state.walk.values)
  | Bit_literal _ | Bit_pin _ | Bit_skip -> false

(* [state] after a load of the values that a check at field [j], which is
   present, reads and the walk has not: those of binders before it and its
   own, bound, and that of a literal or pin [j], in the last window. *)
let read_at cx state j builder =
  let bits = plain cx in
  let is_content = Bit_code.is_content cx.subject.fields.(j) in
  let load state (window : Bit_windows.t) =
    let first =
      match window.fields with
      | (first, _) :: _ -> first
      | [] -> Internal_error.at (span cx) "a window of no field"
    in
    let loaded = load bits cx.subject builder window (start_of cx state first) in
    let bound walk (i, distance) =
      if i = j && is_content then walk
      else bind bits cx.subject builder loaded ~distance i walk
    in
    { state with
      walk = List.fold_left bound state.walk window.fields;
      loaded = Some (window, loaded) }
  in
  let has_value i = (i = j && is_content) || (i <= j && awaited cx state i) in
  List.fold_left load state (Bit_windows.divide cx.subject.pattern.layout ~has_value)

(* The outcome from field [j] on, where the input ends before the end of
   field [absent], which is placed.  A field that no check reads is passed
   over: where the input ends inside it or after it, the bits missing of
   the known extent are the same. *)
let rec short cx state ~absent j builder =
  if j >= absent then need cx state builder
  else if not (decides cx j) then short cx state ~absent (j + 1) builder
  else
    let onward state builder =
      due cx state j
        (fun state -> fitting cx state (fun state -> short cx state ~absent (j + 1)))
        builder
    in
    let present builder =
      let state = read_at cx state j builder in
      match state.loaded with
      | Some (window, loaded) when Bit_code.is_content cx.subject.fields.(j) ->
          run_matches cx loaded
            [ (j, List.assoc j window.fields) ]
            ~fails:(bad cx Literal (start_of cx state j))
            (onward state) builder
      | Some _ | None -> onward state builder
    in
    reaches cx (start_of cx state (j + 1)) ~short:(need cx state) present builder

(* An input that reaches the known extent *)

let finished cx state used builder : Core_ir.tree =
  let bound = with_views (plain cx) builder cx.subject state.walk in
  Jump
    {
      join = done_join;
      arguments =
        passed cx.arms.used (fun () -> used builder)
        @ List.map (value_of bound) cx.arms.given;
    }

(* The outcome from field [j] on, every field before it present and its
   checks passed. *)
let rec take cx state j builder =
  if j < state.present then taken cx state j builder
  else if state.present < state.placed then
    (* The extent grew at the field before, or this is the first one. *)
    let ends_short builder =
      fitting cx state (fun state -> short cx state ~absent:(state.placed - 1) j) builder
    in
    reaches cx (extent cx state) ~short:ends_short
      (fun builder -> take cx { state with present = state.placed; end_owed = None } j builder)
      builder
  else if j = count cx then
    finished cx state
      (fun builder -> Bit_code.int_position (plain cx) builder (span cx) (extent cx state))
      builder
  else
    (* The rest of the input. *)
    let walk = viewed cx.subject j (start_of cx state j) Rest state.walk in
    finished cx { state with walk } (fun _ -> cx.subject.pattern.length) builder

(* The outcome from field [j] on, which is present. *)
and taken cx state j builder =
  let field = cx.subject.fields.(j) in
  let begins (window : Bit_windows.t) =
    match window.fields with (first, _) :: _ -> first = j | [] -> false
  in
  let state =
    match List.find_opt begins cx.subject.windows with
    | None -> state
    | Some window ->
        let loaded = load (plain cx) cx.subject builder window (start_of cx state j) in
        { state with loaded = Some (window, loaded) }
  in
  let member =
    match state.loaded with
    | None -> None
    | Some (window, loaded) ->
        Option.map
          (fun distance -> (window, loaded, distance))
          (List.assoc_opt j window.fields)
  in
  match (field.written.term, member) with
  | (Bit_literal _ | Bit_pin _), Some (window, loaded, distance) ->
      let later = List.filter (fun (i, _) -> i > j) window.fields in
      let run = run_from cx (j, distance) later in
      run_matches cx loaded run
        ~fails:(blame cx state loaded run)
        (take cx state (j + List.length run))
        builder
  | (Bit_literal _ | Bit_pin _), None ->
      Internal_error.at field.written.term_span "a literal or pin in no window"
  | (Bit_bind _ | Bit_skip), _ ->
      let walk =
        match member with
        | Some (_, loaded, distance) ->
            bind (plain cx) cx.subject builder loaded ~distance j state.walk
        | None -> state.walk
      in
      let walk = viewed cx.subject j (start_of cx state j) (width_of cx state j) walk in
      let next state builder =
        (* The comparison that comes next shows that the extent fits. *)
        if j + 1 < state.present then fitting cx state (fun state -> take cx state (j + 1)) builder
        else take cx state (j + 1) builder
      in
      due cx { state with walk } j next builder

(* [p] naming only the variables of [given]. *)
let naming given (p : Core_ir.bit_pattern) : Core_ir.bit_pattern =
  let is_given var = List.exists (Core_name.same_var var) given in
  let only (named : Core_ir.bit_field) : Core_ir.bit_field =
    match named with
    | Value var when not (is_given var) -> No_leaf
    | View { offset; length } ->
        View { offset = Option.bind offset (fun v -> if is_given v then Some v else None);
               length = Option.bind length (fun v -> if is_given v then Some v else None) }
    | Value _ | No_leaf | Pinned _ -> named
  in
  { p with fields = List.map only p.fields }

(* The fields before the first whose end check is not static, with their
   places. *)
let placed_statically cx state =
  let rec place state j =
    let static_end =
      j < count cx
      && List.exists
           (fun ((check : Bit_layout_check.check), (due : Bit_layout_check.due)) ->
             match (check, due) with
             | End, Static -> true
             | End, Due_at _ | (Presence | Content | Size | Start), _ -> false)
           (Bit_layout_check.checks (schedule cx) j)
    in
    match if static_end then Bit_layout_check.static_width (schedule cx) j else None with
    | None -> state
    | Some width ->
        let start = start_of cx state j in
        let starts =
          Int_map.add (j + 1) { start with delta = start.delta + width } state.starts
        in
        place
          { state with placed = j + 1; starts; longest = Some (start.delta + width) }
          (j + 1)
  in
  place state 0

let tree names p arms =
  Bit_code.grown names (fun builder ->
      let subject =
        subject_of (Bit_code.unchecked names) builder ~late:false (naming arms.given p)
      in
      let cx = { names; subject; arms } in
      let start =
        {
          walk = { bound = Core_map.empty; values = subject.known; views = [] };
          starts = Int_map.singleton 0 { Bit_code.anchor = None; delta = 0 };
          widths = Int_map.empty;
          placed = 0;
          present = 0;
          longest = Some 0;
          end_owed = None;
          loaded = None;
        }
      in
      let state = placed_statically cx start in
      (* Fields of no bits are present in every input. *)
      let state =
        if (extent cx state).delta = 0 then { state with present = state.placed } else state
      in
      take cx state 0 builder)
