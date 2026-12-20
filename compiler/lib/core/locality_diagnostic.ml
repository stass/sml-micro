(* Locality_diagnostic: each finding of Locality_check placed at the
   operation that retains a value, with the value, its origin and a copy
   destination named by the places the facts' sources give. *)

module Row = Locality_facts.Row

(* The span of what [symbol] stands for. *)
let span (facts : Locality_facts.t) symbol =
  match facts.source symbol with
  | Some (Var v) -> Core_name.var_span v
  | Some (Func f) -> Core_name.func_span f
  | Some (Region r) -> Core_name.region_span r
  | Some (Site site) -> site
  | None -> Internal_error.unlocated ("Locality_diagnostic: no source for " ^ symbol)

(* The rows a diagnostic reads besides the sources: the function each
   region parameter belongs to, and the value at each position of a
   function's parameters and results. *)
type index = {
  facts : Locality_facts.t;
  passed_to : (string, string) Hashtbl.t;  (** region parameter -> its function *)
  params : (string * int, string) Hashtbl.t;  (** function, position -> value *)
  returns : (string * int, string) Hashtbl.t;  (** function, position -> value *)
}

let index (facts : Locality_facts.t) =
  let x =
    {
      facts;
      passed_to = Hashtbl.create 8;
      params = Hashtbl.create 64;
      returns = Hashtbl.create 64;
    }
  in
  List.iter
    (fun (row : Row.t) ->
      match row with
      | Region_param { fn; id } -> Hashtbl.replace x.passed_to id fn
      | Param { fn; index; value; mark = _ } -> Hashtbl.replace x.params (fn, index) value
      | Return { fn; index; value } -> Hashtbl.replace x.returns (fn, index) value
      | Fn _ | Native _ | Ascribed _ | Fntype _ | Type_param _ | Type_result _ | Type_region _
      | Type_param_function _ | Type_result_function _ | Value _ | Function _ | Block _
      | Within _ | Tail _ | Env _ | Heap_alloc _ | Region_alloc _ | Standalone _ | Flow _
      | Call_result _ | Block_result _ | Part _ | Store _ | Closure _ | Capture _ | Call _
      | Direct _ | Indirect _ | Call_arg _ | Call_env _ | Call_region _ | Known_code _ ->
          ())
    facts.rows;
  x

(* Where [symbol] stands, said from a diagnostic at [here]: its line and
   column in the same file, or the whole of Span.describe in another. *)
let place x ~here symbol = Span.describe_from ~here (span x.facts symbol)

(* What an origin is: a region a function is passed, a region block, the
   region open around a while loop, or a parameter marked [local], the
   strict origins the checker reports.  A loop's region is passed to the
   function lowering makes of the loop, which the program did not write,
   so it is described by the loop, not by that function. *)
let origin x ~here symbol =
  let place = place x ~here in
  let binder =
    match x.facts.source symbol with
    | Some (Region region) -> Some (Core_name.region_binder region)
    | Some (Var _ | Func _ | Site _) | None -> None
  in
  match (binder, Hashtbl.find_opt x.passed_to symbol) with
  | Some Loop, _ -> Core_name.region_described Loop ~place:(place symbol)
  | (Some (Block _ | Parameter) | None), Some fn ->
      Core_name.region_described Parameter ~place:(place fn)
  | Some binder, None -> Core_name.region_described binder ~place:(place symbol)
  | None, None -> "the `local` parameter at " ^ place symbol

(* The value [v] that borrows from [o]: the origin itself when [v] is the
   parameter it names. *)
let value x ~here v o =
  if v = o then origin x ~here o
  else Printf.sprintf "the value at %s, which borrows from %s" (place x ~here v) (origin x ~here o)

(* Where to put a value that borrows from [o] so that it outlives [o]: on
   the heap, built there or copied, or, for a [local] parameter, keep the
   parameter unmarked so the caller lends no local value. *)
let advice x ~here o =
  match (Hashtbl.find_opt x.passed_to o, x.facts.source o) with
  | Some _, _ | None, Some (Region _) ->
      "build that value on the heap instead of in the region, or copy it to the heap first"
  | None, (Some (Var _ | Func _ | Site _) | None) ->
      "copy that value to the heap first, or leave the `local` mark off the parameter at "
      ^ place x ~here o

(* The symbol a finding stands at, and its text from there. *)
let describe x (finding : Locality_check.finding) =
  let at symbol text =
    let here = span x.facts symbol in
    (here, text ~place:(place x ~here) ~value:(value x ~here) ~advice:(advice x ~here))
  in
  (* The value at [position] of function [fn] in [table], or [fn] itself
     when no value of a borrowing type stands there. *)
  let position table fn position = Option.value ~default:fn (Hashtbl.find_opt table (fn, position)) in
  match finding with
  | Local_in_heap_object { whole; part; origin } ->
      at whole (fun ~place:_ ~value ~advice ->
          Printf.sprintf "this heap object holds %s; %s" (value part origin) (advice origin))
  | Heap_closure_captures_local { closure; value = v; origin } ->
      at closure (fun ~place:_ ~value ~advice ->
          Printf.sprintf "this closure, built on the heap, captures %s; %s" (value v origin)
            (advice origin))
  | Closure_retains_local_capture { closure; value = v; code = _; origin } ->
      at closure (fun ~place:_ ~value ~advice ->
          Printf.sprintf
            "this closure, built in a region, captures %s, and its code keeps what the closure \
             captures; %s"
            (value v origin) (advice origin))
  | Local_argument_retained { call; index = _; value = v; origin } ->
      at call (fun ~place:_ ~value ~advice ->
          Printf.sprintf "this call passes %s, to a parameter that the function it calls keeps or that its \
             type leaves unmarked; %s"
            (value v origin) (advice origin))
  | Local_in_mutable_field { store; target; value = v; origin } ->
      at store (fun ~place ~value ~advice ->
          Printf.sprintf "this write stores %s, in the mutable field of the value at %s; %s"
            (value v origin) (place target) (advice origin))
  | Block_result_borrows_block { block; value = v } ->
      at block (fun ~place ~value:_ ~advice:_ ->
          Printf.sprintf
            "the result of this region block, the value at %s, borrows from the block's own \
             region; copy that value to the heap, or to a region that encloses the block, \
             before the block ends"
            (place v))
  | Fn_use_retains_local_param { code; type_ = _; index } ->
      at code (fun ~place ~value:_ ~advice:_ ->
          Printf.sprintf
            "this function keeps its parameter at %s, which the signature it is used through \
             marks `local`; copy that parameter to the heap before keeping it"
            (place (position x.params code index)))
  | Fn_use_result_borrows { code; type_ = _; result } ->
      at code (fun ~place ~value:_ ~advice:_ ->
          Printf.sprintf
            "this function's result at %s can borrow from a `local` parameter, a region it is \
             passed or what its closure captures, but the type it is used at leaves that \
             result unmarked; copy the result to the heap before returning it"
            (place (position x.returns code result)))
  | Region_never_left { call; fn; block; callee = _ } ->
      at call (fun ~place ~value:_ ~advice:_ ->
          Printf.sprintf
            "this call is the last thing the region block at %s does and leads back to the \
             function at %s, so each turn opens one more region and leaves none; end the \
             block, then call"
            (place block) (place fn))

let diagnostics facts findings =
  let key ((span : Span.t), text) =
    (Source_text.escaped_path span.file, span.start.line, span.start.column, text)
  in
  let x = index facts in
  List.map (describe x) findings
  |> List.sort_uniq (fun a b -> compare (key a) (key b))
