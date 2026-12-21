(* Arity_raising: full applications of a function that only builds a
   closure made direct calls of a clone of the closure's code.  Two walks:
   [copy] makes a clone's body, [block] rewrites the calls. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Int_map = Map.Make (Int)

module Func_order = struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end

module Func_map = Map.Make (Func_order)
module Func_set = Set.Make (Func_order)

type switch = Raise | Keep_arity

(* Copies *)

(* The variable a copied body uses in place of [var]: its copy, or [var]
   itself where the copy does not define it. *)
let copied renaming var =
  Option.value ~default:var (Var_map.find_opt var renaming)

let copied_operand renaming (o : Core_ir.operand) : Core_ir.operand =
  match o with Var var -> Var (copied renaming var) | Constant _ -> o

let fresh names renaming var =
  let copy =
    Core_name.var names (Core_name.var_name var) (Core_name.var_type var)
      (Core_name.var_span var)
  in
  (Var_map.add var copy renaming, copy)

(* [copy names renaming block]: [block] with every variable it defines
   new, read through [renaming], which maps each variable defined so far
   to its copy. *)
let rec copy names renaming (block : Core_ir.block) : Core_ir.block =
  let renaming, reversed =
    List.fold_left
      (fun (renaming, reversed) (b : Core_ir.binding) ->
        let computation = copy_computation names renaming b.computation in
        let renaming, defined = List.fold_left_map (fresh names) renaming b.defined in
        (renaming, { b with defined; computation } :: reversed))
      (renaming, []) block.bindings
  in
  {
    bindings = List.rev reversed;
    result = List.map (copied_operand renaming) block.result;
  }

and copy_computation names renaming (c : Core_ir.computation) : Core_ir.computation =
  let op = copied_operand renaming in
  match c with
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      Core_ir.map_operands op c
  | Match o ->
      Match { subjects = List.map op o.subjects; rules = List.map (copy_rule names renaming) o.rules }
  | Decide o ->
      Decide
        {
          joins = List.map (copy_join names renaming) o.joins;
          tree = copy_tree names renaming o.tree;
        }
  | Region_block _ ->
      Internal_error.unlocated
        "Arity_raising: a copy of a region block, which would define its region twice"

and copy_rule names renaming (r : Core_ir.rule) : Core_ir.rule =
  let renaming, patterns = List.fold_left_map (copy_pattern names) renaming r.patterns in
  {
    patterns;
    guard = Option.map (copy names renaming) r.guard;
    body = copy names renaming r.body;
  }

and copy_pattern names renaming (p : Core_ir.pattern) =
  match p with
  | Pat_wildcard | Pat_constant _ -> (renaming, p)
  | Pat_constructor o ->
      let renaming, payload = List.fold_left_map (copy_pattern names) renaming o.payload in
      (renaming, Pat_constructor { o with payload })
  | Pat_bind o ->
      let renaming, var = fresh names renaming o.var in
      let renaming, pattern = copy_pattern names renaming o.pattern in
      (renaming, Pat_bind { var; pattern })

and copy_join names renaming (j : Core_ir.join) : Core_ir.join =
  let renaming, join_parameters = List.fold_left_map (fresh names) renaming j.join_parameters in
  { join_parameters; join_body = copy names renaming j.join_body }

and copy_tree names renaming (t : Core_ir.tree) : Core_ir.tree =
  match t with
  | Jump o -> Jump { o with arguments = List.map (copied_operand renaming) o.arguments }
  | Switch o ->
      Switch
        {
          subject = copied_operand renaming o.subject;
          cases = List.map (copy_case names renaming) o.cases;
          default = Option.map (copy_tree names renaming) o.default;
        }
  | Guard o ->
      Guard
        {
          guard = copy names renaming o.guard;
          pass = copy_tree names renaming o.pass;
          fail = copy_tree names renaming o.fail;
        }

and copy_case names renaming (c : Core_ir.case) : Core_ir.case =
  match c with
  | Value_case o -> Value_case { o with tree = copy_tree names renaming o.tree }
  | Constructor_case o ->
      let renaming, fields =
        List.fold_left_map
          (fun renaming field ->
            match field with
            | None -> (renaming, None)
            | Some var ->
                let renaming, var = fresh names renaming var in
                (renaming, Some var))
          renaming o.fields
      in
      Constructor_case { o with fields; tree = copy_tree names renaming o.tree }

(* The clone of [code], named [name]: direct code of the same parameters,
   captures and results, its body a copy. *)
let clone names (code : Core_ir.func) name : Core_ir.func =
  if Option.is_some code.region then
    Internal_error.unlocated
      "Arity_raising: a clone of code that takes a region, which would define it twice";
  let renaming, parameters = List.fold_left_map (fresh names) Var_map.empty code.parameters in
  Core_ir.func_taking_no_region
    ~name
    ~parameters
    ~captured:code.captured
    ~results:code.results
    ~marks:code.marks
    ~annotations:code.annotations
    ~body:(copy names renaming code.body)

(* Rewriting *)

(* [functions] every function of the input by name; [declined] the codes
   never cloned, since a clone of each made a function over the limits of
   a call a function of its own; [clones] the clone of each code cloned so
   far; [to_build] the clones named but not yet made, in the order they
   were named. *)
type state = {
  names : Core_name.supply;
  functions : Core_ir.func Func_map.t;
  closures : Core_name.func Int_map.t;
      (* the code of each constant object that is a closure, by number *)
  declined : Func_set.t;
  mutable clones : Core_name.func Func_map.t;
  to_build : (Core_ir.func * Core_name.func) Queue.t;
}

let find state name =
  match Func_map.find_opt name state.functions with
  | Some func -> func
  | None -> Internal_error.unlocated "Arity_raising: a call of an undeclared function"

(* Every function [block] calls directly, nested blocks included. *)
let callees (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      match b.computation with
      | Call { callee; region = _; arguments = _; contract = _ } -> [ callee ]
      | Call_with_environment { callee; region = _; environment = _; arguments = _ } ->
          [ callee ]
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _
      | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Match _ | Decide _ | Region_block _ ->
          [])
    (Core_tree.bindings block)

(* Code is cloned only where the walk does not decline it and it opens
   no region: a clone of its region parameter or of a region block would
   define that region twice. *)
let clonable state code =
  let func = find state code in
  (not (Func_set.mem code state.declined))
  && Option.is_none func.region
  && not (Core_tree.opens_region func.body)

(* The code and the captures of the closure that is the whole body of
   [func], where that code may be cloned: one [Fn], or no binding and a
   constant closure, which captures nothing. *)
let builds_closure state (func : Core_ir.func) =
  match func.body.bindings with
  | [] -> (
      match func.body.result with
      | [ Constant (Object { object_id; object_type = _ }) ] -> (
          match Int_map.find_opt object_id state.closures with
          | Some code when clonable state code -> Some (code, [])
          | Some _ | None -> None)
      | [ Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ]
      | [ Var _ ] | [] | _ :: _ :: _ ->
          None)
  | _ :: _ :: _ -> None
  | [ binding ] -> (
      match binding.computation with
      | Fn { code; placement = Heap; captures } ->
          if
            One_continuation.gives_exactly binding.defined func.body.result
            && clonable state code
          then Some (code, captures)
          else None
      (* Removing a closure placed in a region would remove an allocation
         in that region. *)
      | Fn { placement = In _; code = _; captures = _ }
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Match _ | Decide _
      | Region_block _ ->
          None)

(* The clone of [code], named here on its first call. *)
let clone_of state code =
  match Func_map.find_opt code state.clones with
  | Some name -> name
  | None ->
      let name = Core_name.func state.names (Core_name.func_name code) (Core_name.func_span code) in
      state.clones <- Func_map.add code name state.clones;
      Queue.add (find state code, name) state.to_build;
      name

(* A closure whose making the walk removed: the function whose whole body
   makes it, and the arguments the removed call passed that function. *)
type removed = { builder : Core_ir.func; arguments : Core_ir.operand list }

(* For each variable a function reads, whether it reads it once, as the
   callee of a [Call_value]. *)
let applied_once body =
  List.fold_left
    (fun once ((o : Core_ir.operand), applied) ->
      match o with
      | Var var ->
          Var_map.update var
            (function None -> Some applied | Some _ -> Some false)
            once
      | Constant _ -> once)
    Var_map.empty (Core_tree.uses body)

let is_applied_once once var = Var_map.find_opt var once = Some true

let removed_at removed (callee : Core_ir.operand) =
  match callee with Var value -> Var_map.find_opt value removed | Constant _ -> None

(* [applied state closure arguments]: the code of the removed [closure]
   and what a call of its clone passes for an application of the closure
   to [arguments]: those, then the closure's captures, each parameter of
   its builder the argument the removed call gave it. *)
let applied state { builder; arguments = given } arguments =
  match builds_closure state builder with
  | None -> Internal_error.unlocated "Arity_raising: a removed call builds no closure"
  | Some (code, captures) ->
      if List.compare_lengths builder.parameters given <> 0 then
        Internal_error.unlocated "Arity_raising: parameters and arguments do not match";
      let given =
        List.fold_left2
          (fun map parameter argument -> Var_map.add parameter argument map)
          Var_map.empty builder.parameters given
      in
      let captured (o : Core_ir.operand) =
        match o with
        | Var var -> (
            match Var_map.find_opt var given with
            | Some argument -> argument
            | None -> Internal_error.unlocated "Arity_raising: a capture not a parameter")
        | Constant _ -> o
      in
      (code, arguments @ List.map captured captures)

(* [block state once removed b]: [b] with each call of a function that
   builds a closure, whose answer is applied once, removed, and the
   application a call of the clone.  [removed] holds the closures removed
   in the blocks that enclose [b], whose application [b] may hold. *)
let rec block state once removed (b : Core_ir.block) : Core_ir.block =
  let _, reversed =
    List.fold_left
      (fun (removed, reversed) binding -> rewrite state once removed reversed binding)
      (removed, []) b.bindings
  in
  { b with bindings = List.rev reversed }

and rewrite state once removed reversed (b : Core_ir.binding) =
  (* The answer of [builder] called with [arguments], removed where its
     one use is an application and [builder] builds a closure; else the
     binding [kept ()], made only then, since making a call of a clone
     names the clone. *)
  let remove_or_keep builder arguments kept =
    match b.defined with
    | [ value ] when is_applied_once once value && builds_closure state builder <> None ->
        (Var_map.add value { builder; arguments } removed, reversed)
    | [] | [ _ ] | _ :: _ :: _ -> (removed, kept () :: reversed)
  in
  match b.computation with
  | Call { callee; region = None; arguments; contract = _ } ->
      remove_or_keep (find state callee) arguments (fun () -> b)
  | Call_value { callee; applied = _; region = None; arguments } -> (
      match removed_at removed callee with
      | None -> (removed, b :: reversed)
      | Some closure ->
          let code, arguments = applied state closure arguments in
          remove_or_keep (find state code) arguments (fun () ->
              {
                b with
                computation =
                  Core_ir.call_passing_none ~callee:(clone_of state code) ~arguments ~contract:None;
              }))
  (* A call that passes a region is kept: removing it would remove the
     passing of a region, and a closure it applies is one of code that
     takes a region, which is never cloned. *)
  | Call { region = Some _; callee = _; arguments = _; contract = _ }
  | Call_value { region = Some _; callee = _; applied = _; arguments = _ }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call_with_environment _
  | Fn _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
  | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _ | Match _ | Decide _ | Region_block _ ->
      ( removed,
        { b with computation = Core_ir.map_sub_blocks (block state once removed) b.computation }
        :: reversed )

let rewritten state (func : Core_ir.func) =
  Core_ir.updated func ~body:(block state (applied_once func.body) Var_map.empty func.body)

(* [attempt names p declined]: [p] rewritten, no code of [declined]
   cloned, and the clone of each code it cloned. *)
let attempt names (p : Core_ir.program) declined =
  let state =
    {
      names;
      functions =
        List.fold_left
          (fun map (func : Core_ir.func) -> Func_map.add func.name func map)
          Func_map.empty p.functions;
      closures =
        List.fold_left
          (fun map (o : Core_ir.constant_object) ->
            match o.contents with
            | Closure code -> Int_map.add o.object_id code map
            | Elements _ | Construction _ | Singleton _ -> map)
          Int_map.empty p.objects;
      declined;
      clones = Func_map.empty;
      to_build = Queue.create ();
    }
  in
  let functions = List.map (rewritten state) p.functions in
  (* A clone's body may call further clones, made after it. *)
  let rec clones made =
    match Queue.take_opt state.to_build with
    | None -> List.rev made
    | Some (code, name) -> clones (rewritten state (clone names code name) :: made)
  in
  ({ p with functions = functions @ clones [] }, state.clones)

(* The codes, of those [clones] maps to their clones in [raised], whose
   clone is one of the functions [over] or calls one, directly or through
   other functions. *)
let reaching (raised : Core_ir.program) clones over =
  let functions =
    List.fold_left
      (fun map (func : Core_ir.func) -> Func_map.add func.name func map)
      Func_map.empty raised.functions
  in
  let rec reached seen = function
    | [] -> seen
    | name :: rest when Func_set.mem name seen -> reached seen rest
    | name :: rest ->
        let called =
          match Func_map.find_opt name functions with
          | Some func -> callees func.body
          | None -> []
        in
        reached (Func_set.add name seen) (called @ rest)
  in
  Func_map.fold
    (fun code clone codes ->
      let calls = reached Func_set.empty [ clone ] in
      if List.exists (fun name -> Func_set.mem name calls) over then
        Func_set.add code codes
      else codes)
    clones Func_set.empty

(* The pass keeps the verdict on the limits of a call, taken on [p]: a
   clone gives each function its body calls, at any depth, a second place
   it is entered from, so a function over the limits built in place in
   [p] may become a function of its own, a call no verdict judged.  Each
   attempt is judged whole, as the verdict judges [p]; the codes whose
   clones reach a function over the limits are declined and the pass made
   again, so each attempt clones fewer codes, and with none to decline [p]
   is kept as it is.  The validation that judged the kept attempt is the
   result, so the output is validated once. *)
let program switch names layout (p : Core_ir.program) =
  match switch with
  | Keep_arity -> Core_check.check p
  | Raise ->
      let rec within_limits declined =
        let raised, clones = attempt names p declined in
        match Core_check.check raised with
        | Error _ as refused -> refused
        | Ok checked as accepted -> (
            match Call_limits.over_limits layout checked with
            | [] -> accepted
            | over ->
                let codes = reaching raised clones over in
                if Func_set.is_empty codes then Core_check.check p
                else within_limits (Func_set.union declined codes))
      in
      within_limits Func_set.empty
