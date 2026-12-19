(* Known_closures: the known captures of a core program as a fixpoint, and
   the calls through known closures made direct.

   Data flow.  The program is read once into its bindings, nested blocks
   included.  From them come [fn_codes], the code each variable a [Fn]
   defines is a closure of, and the sites: each value a plain [Call] or a
   [Fn] gives the parameter of a capture of one leaf.  [settle] then
   joins, for each such parameter, what every site gives it, until
   nothing changes; [program] marks the captures and rewrites the calls.
   Which values are closures of which code, and which arguments go to
   which capture, are Core_check's rules, used here as it states them.

   Invariant.  What a parameter holds only rises in [knowledge]'s order
   ([Unreached], then one [Closure_of], then [Unknown]), so [settle]
   ends.  At the end no parameter is [Unreached], so a capture marked
   known receives from every site a value Core_check knows to be a
   closure of its code. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* What the values a parameter receives are, joined over the sites giving
   it one: none seen yet, closures of one code, or anything else. *)
type knowledge = Unreached | Closure_of of Core_name.func | Unknown

let join a b =
  match (a, b) with
  | Unreached, k | k, Unreached -> k
  | Closure_of x, Closure_of y when Core_name.same_func x y -> a
  | (Closure_of _ | Unknown), (Closure_of _ | Unknown) -> Unknown

let same_knowledge a b =
  match (a, b) with
  | Unreached, Unreached | Unknown, Unknown -> true
  | Closure_of x, Closure_of y -> Core_name.same_func x y
  | (Unreached | Closure_of _ | Unknown), _ -> false

(* [one_leaf func values]: of [values], cut as Core_check cuts [func]'s
   parameters, the one for each capture of one leaf, in the order of its
   captures; [None] for a capture of several leaves, which is never known
   here, and for every capture where [values] are too few. *)
let one_leaf (func : Core_ir.func) values =
  match Core_check.split_by_capture func values with
  | Some (_, by_capture) ->
      List.map (function [ value ] -> Some value | [] | _ :: _ :: _ -> None)
        by_capture
  | None -> List.map (fun _ -> None) func.captured

(* Every binding of [block], those of its nested blocks included. *)
let rec bindings_of (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      binding
      ::
      (match binding.computation with
      | Match { rules; subjects = _ } ->
          List.concat_map
            (fun (rule : Core_ir.rule) ->
              List.concat_map bindings_of (Option.to_list rule.guard @ [ rule.body ]))
            rules
      | Decide { joins; tree } ->
          List.concat_map bindings_of (Core_tree.guards tree)
          @ List.concat_map
              (fun (join : Core_ir.join) -> bindings_of join.join_body)
              joins
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _
      | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
      | Length _ ->
          []))
    block.bindings

(* The code each variable a [Fn] among [bindings] defines is a closure
   of. *)
let fn_codes_of bindings =
  List.fold_left
    (fun fn_codes binding ->
      List.fold_left
        (fun fn_codes (closure, code) -> Var_map.add closure code fn_codes)
        fn_codes
        (Core_check.closures_defined binding))
    Var_map.empty bindings

(* Each value a binding among [bindings] gives the parameter of a capture
   of one leaf, as (parameter, value): the captured arguments of a plain
   [Call] and the captures of a [Fn].  A callee [declarations] lacks is
   Core_check's to refuse; it gives no site here. *)
let sites_of declarations bindings =
  let given callee values =
    match Func_map.find_opt callee declarations with
    | None -> []
    | Some (func : Core_ir.func) ->
        List.filter_map
          (function
            | Some parameter, Some value -> Some (parameter, value)
            | (None | Some _), _ -> None)
          (List.combine (one_leaf func func.parameters) (one_leaf func values))
  in
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      match binding.computation with
      | Call { callee; arguments } -> given callee arguments
      | Fn { code; captures } -> given code captures
      | Operation _ | Integer_operation _ | Convert _ | Fault _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _
      | Decide _ ->
          [])
    bindings

(* What [value], given at a site, is by [knowledge]: a closure of the code
   Core_check judges it one of, where the parameters whose knowledge is a
   closure count as known; still unreached where it is a parameter no
   site has reached yet; anything else otherwise. *)
let judge fn_codes knowledge (value : Core_ir.operand) =
  let known var =
    match (Var_map.find_opt var fn_codes, Var_map.find_opt var knowledge) with
    | Some code, _ | None, Some (Closure_of code) -> Some code
    | None, (Some (Unreached | Unknown) | None) -> None
  in
  match (Core_check.closure_code ~known value, value) with
  | Some code, _ -> Closure_of code
  | None, Var var -> (
      match Var_map.find_opt var knowledge with
      | Some Unreached -> Unreached
      | Some (Closure_of _ | Unknown) | None -> Unknown)
  | None, Constant _ -> Unknown

(* Joins what every site gives each parameter into [knowledge] until
   nothing changes. *)
let rec settle fn_codes sites knowledge =
  let next =
    List.fold_left
      (fun next (parameter, value) ->
        Var_map.update parameter
          (Option.map (fun held ->
               join held (judge fn_codes knowledge value)))
          next)
      knowledge sites
  in
  if Var_map.equal same_knowledge next knowledge then knowledge
  else settle fn_codes sites next

let rec rewrite_block known (block : Core_ir.block) : Core_ir.block =
  {
    block with
    bindings =
      List.map
        (fun (binding : Core_ir.binding) ->
          { binding with computation = rewrite known binding.computation })
        block.bindings;
  }

(* A call through a known closure becomes a direct call of its code. *)
and rewrite known (computation : Core_ir.computation) : Core_ir.computation =
  match computation with
  | Call_value { callee = Var var as environment; arguments } -> (
      match Var_map.find_opt var known with
      | Some code ->
          Call_with_environment { callee = code; environment; arguments }
      | None -> computation)
  | Match { subjects; rules } ->
      Match
        {
          subjects;
          rules =
            List.map
              (fun (rule : Core_ir.rule) ->
                {
                  rule with
                  guard = Option.map (rewrite_block known) rule.guard;
                  body = rewrite_block known rule.body;
                })
              rules;
        }
  | Decide { joins; tree } ->
      Decide
        {
          joins =
            List.map
              (fun (join : Core_ir.join) ->
                { join with join_body = rewrite_block known join.join_body })
              joins;
          tree = Core_tree.map_guards (rewrite_block known) tree;
        }
  | Call_value { callee = Constant _; arguments = _ }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Construct _ | New_ref _ | Read_ref _
  | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      computation

let program (program : Core_ir.program) =
  let declarations =
    List.fold_left
      (fun declarations (func : Core_ir.func) ->
        Func_map.add func.name func declarations)
      Func_map.empty program.functions
  in
  let bindings =
    List.concat_map
      (fun (func : Core_ir.func) -> bindings_of func.body)
      program.functions
  in
  let fn_codes = fn_codes_of bindings in
  let sites = sites_of declarations bindings in
  (* The parameter of each capture of one leaf, unreached; those of an
     entry's captures unknown from the start, as an entry's arguments come
     from outside. *)
  let start =
    List.fold_left
      (fun start (func : Core_ir.func) ->
        let first =
          if List.exists (Core_name.same_func func.name) program.entries then
            Unknown
          else Unreached
        in
        List.fold_left
          (fun start parameter -> Var_map.add parameter first start)
          start
          (List.filter_map Fun.id (one_leaf func func.parameters)))
      Var_map.empty program.functions
  in
  let reached = settle fn_codes sites start in
  (* A parameter still unreached is given nothing but its own unreached
     values: no value ever reaches it, and it is not known.  Settling again
     with it unknown spreads that to the parameters it gives values to. *)
  let settled =
    settle fn_codes sites
      (Var_map.map
         (function Unreached -> Unknown | (Closure_of _ | Unknown) as k -> k)
         reached)
  in
  let held_code = function
    | Closure_of code -> Some code
    | Unreached | Unknown -> None
  in
  let known =
    Var_map.union
      (fun _ code _ -> Some code)
      fn_codes
      (Var_map.filter_map (fun _ held -> held_code held) settled)
  in
  let mark (func : Core_ir.func) =
    List.map2
      (fun (capture : Core_ir.capture) parameter ->
        let held parameter =
          Option.bind (Var_map.find_opt parameter settled) held_code
        in
        { capture with known = Option.bind parameter held })
      func.captured
      (one_leaf func func.parameters)
  in
  {
    program with
    functions =
      List.map
        (fun (func : Core_ir.func) ->
          {
            func with
            captured = mark func;
            body = rewrite_block known func.body;
          })
        program.functions;
  }
