(* Call_depth: see call_depth.mli.

   The functions are the nodes of a graph and their calls its edges.  Where a
   call that returns joins two functions of one component, some function can be
   entered again while it waits, any number of times.  A component joined by tail
   calls alone stands as one frame at a time, so its depth is the greatest of its
   members', and the graph of components has no cycle. *)

type call = {
  pc : int;
  record : int option;  (* the slot of the frame record; [None] for a tail call *)
  through_value : bool;
  callees : int list;
}

type unbounded = {
  caller : Core_name.func;
  place : Place.t;
  through_value : bool;
}

type depth = {
  words : int;
  frames : Core_name.func list;
  unbounded : unbounded option;
}

type t = depth array

(* The calls of a function's [code]; [entered] are the functions that its
   calls through a value may enter. *)
let calls_of ~entered (code : Code_sections.func) =
  let rec from pc =
    if pc >= String.length code.code then []
    else
      match Instruction.decode code.code ~pc with
      | Error _ -> Internal_error.unlocated "an emitted instruction does not decode"
      | Ok instruction ->
          let value operand = Instruction.value instruction operand in
          let call record =
            let through_value = not (List.mem Instruction.Function (Instruction.operands instruction.opcode)) in
            let callees = if through_value then entered else [ value Function ] in
            [ { pc; record; through_value; callees } ]
          in
          let calls =
            match (Isa.opcode_info instruction.opcode).flow with
            | Flow_call -> call (Some (value Slot_a))
            | Flow_tail -> call None
            | Flow_seq | Flow_cond | Flow_opening | Flow_jump | Flow_end | Flow_pause | Flow_return | Flow_refusal
              -> []
          in
          calls @ from (pc + Instruction.length instruction)
  in
  from 0

(* The types of the function values that [func] calls. *)
let called_types (func : Ssa_ir.func) =
  let type_of (value : Core_ir.operand) =
    match value with
    | Var var -> Core_name.var_type var
    | Constant (Object { object_type; _ }) -> object_type
    | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
        Internal_error.at (Core_name.func_span func.name) "a call through a constant of no function"
  in
  List.map type_of (Recursion.called_values func)

(* For each function ID, the functions that a call through a value there may
   enter.  Functions of equal code are emitted as one, so the types of the values
   it calls are those that any of them calls. *)
let entered_through_values (program : Emit.program) (functions : Ssa_ir.func list) shapes =
  let named code = List.find (fun (func : Ssa_ir.func) -> Core_name.same_func func.name code) functions in
  let closures =
    List.filter_map
      (fun (shape : Layout.shape) ->
        match shape.subject with
        | Closure code -> Some (Ssa_check.closure_type (named code), program.function_id code)
        | Constructor _ | Object _ -> None)
      (Layout.shape_list shapes)
  in
  let entered = Array.make (List.length program.functions) [] in
  List.iter
    (fun (func : Ssa_ir.func) ->
      let types = called_types func and id = program.function_id func.name in
      let enters (ty, _) = List.exists (Core_type.equal ty) types in
      if types <> [] then
        entered.(id) <- List.map snd (List.filter enters closures) @ entered.(id))
    functions;
  Array.map (List.sort_uniq Int.compare) entered

(* The number of the component of each function, a component after those that it
   calls, and the components in that order. *)
let components successors =
  let components = Components.of_successors successors in
  let number = Array.make (Array.length successors) 0 in
  List.iteri (fun n -> List.iter (fun id -> number.(id) <- n)) components;
  (number, components)

(* What the passes over the functions of one component read. *)
type graph = {
  emitted : Emit.func array;
  calls : call list array;
  component : int array;
  by_name : int array;  (* the components that calls by name alone make *)
}

let graph_of (program : Emit.program) functions shapes =
  let emitted = Array.of_list program.functions in
  let entered = entered_through_values program functions shapes in
  let calls = Array.mapi (fun id (func : Emit.func) -> calls_of ~entered:entered.(id) func.code) emitted in
  let callees calls = List.concat_map (fun call -> call.callees) calls in
  let component, order = components (Array.map callees calls) in
  let named = List.filter (fun (call : call) -> not call.through_value) in
  let by_name, _ = components (Array.map (fun calls -> callees (named calls)) calls) in
  ({ emitted; calls; component; by_name }, order)

let stays_in components (id, call) =
  List.exists (fun callee -> components.(callee) = components.(id)) call.callees

(* The call to name for a component that has no bound, of its calls [sites]: one
   by name that comes back by calls by name; or else one through a value, since
   the calls that come back then need one. *)
let unbounded_call { emitted; component; by_name; _ } sites =
  let inner = List.filter (stays_in component) sites in
  let returns (_, call) = call.record <> None in
  let is_named (_, (call : call)) = not call.through_value in
  if not (List.exists returns inner) then None
  else
    let recursion site = returns site && is_named site && stays_in by_name site in
    let id, call =
      match List.find_opt recursion inner with
      | Some site -> site
      | None -> List.find (fun site -> not (is_named site)) inner
    in
    Some
      { caller = emitted.(id).name; place = List.assoc call.pc emitted.(id).origins;
        through_value = call.through_value }

(* The depths that the calls [sites] of a component give it, each of a function
   outside it, whose own depth is in [depths]. *)
let depths_below { emitted; component; _ } depths sites =
  let below id call callee =
    if component.(callee) = component.(id) then None
    else
      let depth = depths.(callee) in
      match call.record with
      | None -> Some depth
      | Some record ->
          Some
            { depth with words = record + 1 + depth.words;
              frames = emitted.(id).name :: depth.frames }
  in
  List.concat_map (fun (id, call) -> List.filter_map (below id call) call.callees) sites

let deeper a b = if b.words > a.words then b else a

let of_program program functions shapes =
  let graph, order = graph_of program functions shapes in
  let alone (func : Emit.func) =
    { words = func.code.last_slot + 1; frames = [ func.name ]; unbounded = None }
  in
  let depths = Array.map alone graph.emitted in
  let settle members =
    let sites = List.concat_map (fun id -> List.map (fun call -> (id, call)) graph.calls.(id)) members in
    let below = depths_below graph depths sites in
    let own = List.map (Array.get depths) members in
    let deepest = List.fold_left deeper (List.hd own) (own @ below) in
    let unbounded =
      match unbounded_call graph sites with
      | Some _ as call -> call
      | None -> List.find_map (fun depth -> depth.unbounded) below
    in
    List.iter (fun id -> depths.(id) <- { deepest with unbounded }) members
  in
  List.iter settle order;
  depths

let from depths entry = depths.(entry)
