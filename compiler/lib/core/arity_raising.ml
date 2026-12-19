(* Arity_raising: full applications of a function that only builds a
   closure made direct calls of a clone of the closure's code.  Two walks:
   [copy] makes a clone's body, [block] rewrites the calls. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Int_map = Map.Make (Int)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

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
  let ops = List.map op in
  match c with
  | Operation o -> Operation { o with left = op o.left; right = op o.right }
  | Integer_operation o ->
      Integer_operation { o with left = op o.left; right = op o.right }
  | Convert o -> Convert { o with operand = op o.operand }
  | Fault _ -> c
  | Call o -> Call { o with arguments = ops o.arguments }
  | Call_with_environment o ->
      Call_with_environment
        { o with environment = op o.environment; arguments = ops o.arguments }
  | Fn o -> Fn { o with captures = ops o.captures }
  | Call_value o -> Call_value { callee = op o.callee; arguments = ops o.arguments }
  | Construct o -> Construct { o with payload = ops o.payload }
  | New_ref leaves -> New_ref (ops leaves)
  | Read_ref o -> Read_ref { o with ref = op o.ref }
  | Write_ref o -> Write_ref { o with ref = op o.ref; value = op o.value }
  | New_array o -> New_array { length = op o.length; initial = ops o.initial }
  | New_zeroed_array o -> New_zeroed_array { o with length = op o.length }
  | Freeze o -> Freeze (op o)
  | Read_element o -> Read_element { indexed = op o.indexed; index = op o.index }
  | Write_element o ->
      Write_element { array = op o.array; index = op o.index; value = ops o.value }
  | Length o -> Length (op o)
  | Match o ->
      Match { subjects = ops o.subjects; rules = List.map (copy_rule names renaming) o.rules }
  | Decide o ->
      Decide
        {
          joins = List.map (copy_join names renaming) o.joins;
          tree = copy_tree names renaming o.tree;
        }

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
  let renaming, parameters = List.fold_left_map (fresh names) Var_map.empty code.parameters in
  {
    name;
    parameters;
    captured = code.captured;
    results = code.results;
    body = copy names renaming code.body;
  }

(* Rewriting *)

(* [functions] every function of the input by name; [clones] the clone of
   each code cloned so far; [clonable] the answer of [clonable] for each
   code asked so far; [to_build] the clones named but not yet made,
   in the order they were named. *)
type state = {
  names : Core_name.supply;
  layout : Layout.t;
  functions : Core_ir.func Func_map.t;
  closures : Core_name.func Int_map.t;
      (* the code of each constant object that is a closure, by number *)
  mutable clones : Core_name.func Func_map.t;
  mutable clonable : bool Func_map.t;
  to_build : (Core_ir.func * Core_name.func) Queue.t;
}

let find state name =
  match Func_map.find_opt name state.functions with
  | Some func -> func
  | None -> Internal_error.unlocated "Arity_raising: a call of an undeclared function"

(* Every function [block] calls directly, nested blocks included. *)
let rec callees (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      match b.computation with
      | Call { callee; arguments = _ } -> [ callee ]
      | Call_with_environment { callee; environment = _; arguments = _ } ->
          [ callee ]
      | Match { rules; subjects = _ } ->
          List.concat_map callees (List.concat_map Core_tree.rule_blocks rules)
      | Decide { joins; tree } ->
          List.concat_map (fun (j : Core_ir.join) -> callees j.join_body) joins
          @ List.concat_map callees (Core_tree.guards tree)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _
      | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ ->
          [])
    block.bindings

(* Whether [code] may be cloned: the clone fits the limits of a call, and
   so does each function its body calls.  A callee called from one place
   in [code] may be built in place, its limits never judged; called from
   the clone too, it becomes a call of its own, so it must fit.  A
   function deeper down keeps the one place it returns to. *)
let clonable state code =
  match Func_map.find_opt code state.clonable with
  | Some answer -> answer
  | None ->
      let func = find state code in
      let fits name = Call_limits.fits_direct state.layout (find state name) in
      let answer = fits code && List.for_all fits (callees func.body) in
      state.clonable <- Func_map.add code answer state.clonable;
      answer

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
      | Fn { code; captures } ->
          if
            One_continuation.gives_exactly binding.defined func.body.result
            && clonable state code
          then Some (code, captures)
          else None
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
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
  | Call { callee; arguments } -> remove_or_keep (find state callee) arguments (fun () -> b)
  | Call_value { callee; arguments } -> (
      match removed_at removed callee with
      | None -> (removed, b :: reversed)
      | Some closure ->
          let code, arguments = applied state closure arguments in
          remove_or_keep (find state code) arguments (fun () ->
              { b with computation = Call { callee = clone_of state code; arguments } }))
  | Match m ->
      let rule (r : Core_ir.rule) : Core_ir.rule =
        {
          r with
          guard = Option.map (block state once removed) r.guard;
          body = block state once removed r.body;
        }
      in
      (removed, { b with computation = Match { m with rules = List.map rule m.rules } } :: reversed)
  | Decide d ->
      let join (j : Core_ir.join) = { j with join_body = block state once removed j.join_body } in
      ( removed,
        {
          b with
          computation =
            Decide
              {
                joins = List.map join d.joins;
                tree = Core_tree.map_guards (block state once removed) d.tree;
              };
        }
        :: reversed )
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call_with_environment _
  | Fn _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
  | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _ ->
      (removed, b :: reversed)

let rewritten state (func : Core_ir.func) =
  { func with body = block state (applied_once func.body) Var_map.empty func.body }

let program switch names layout (p : Core_ir.program) =
  match switch with
  | Keep_arity -> p
  | Raise ->
      let state =
        {
          names;
          layout;
          functions =
            List.fold_left
              (fun map (func : Core_ir.func) -> Func_map.add func.name func map)
              Func_map.empty p.functions;
          closures =
            List.fold_left
              (fun map (o : Core_ir.constant_object) ->
                match o.contents with
                | Closure code -> Int_map.add o.object_id code map
                | Elements _ | Construction _ -> map)
              Int_map.empty p.objects;
          clones = Func_map.empty;
          clonable = Func_map.empty;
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
      { p with functions = functions @ clones [] }
