(* One_continuation: the graph of calls and continuations, built in one
   walk over the calls of the program, and its dominators.

   Nodes: 0 is the root, function [i] of the program (in its order) is
   node [1 + i], and each continuation site gets the next free number as
   the walk meets it.  A function's verdict is read from its immediate
   dominator: the root's own, another node, or none when unreached. *)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

let gives_exactly defined (result : Core_ir.operand list) =
  List.compare_lengths defined result = 0
  && List.for_all2
       (fun var (operand : Core_ir.operand) ->
         match operand with
         | Var used -> Core_name.same_var var used
         | Constant _ -> false)
       defined result

let passes_position ~rest (binding : Core_ir.binding) ~result =
  List.is_empty rest && gives_exactly binding.defined result

type verdict = Own | In_place | Unreached

(* [functions] gives, by node, the function a node is, or the one that
   holds the site it is; the root has none.  [loops] says of each function's node whether it is
   a loop. *)
type t = {
  nodes : int Func_map.t;
  loops : bool array;
  idom : int array;
  functions : Core_name.func option array;
}

let root = 0

(* The edges found so far, each as (from, to), the next free node, and
   the node of the function that holds each site, the last site first. *)
type graph = {
  mutable edges : (int * int) list;
  mutable next : int;
  mutable site_holders : int list;
}

let add_edge graph from target = graph.edges <- (from, target) :: graph.edges

let node nodes callee =
  match Func_map.find_opt callee nodes with
  | Some node -> node
  | None -> invalid_arg "One_continuation: a call of a function the program does not declare"

(* [calls_in graph nodes ~holder ~tail ~guarded block] adds the edges of
   the calls in [block], a block of the function at node [holder], in
   tail position when [tail].  [guarded] when [block] lies in a guard, of a
   match or, after match compilation, of a decision: match compilation
   copies a guard onto each path that reaches its rule, so a call there may
   be made from several places, and its callee is entered from the root, as
   a function of its own, before match compilation and after it.  So match
   compilation changes no verdict, and the verdict on the limits of a call,
   taken before it, holds for every copy.  A copy given to one call
   (Inlining) is called from there alone, in a guard too. *)
let rec calls_in graph nodes ~holder ~tail ~guarded (block : Core_ir.block) =
  let rec walk = function
    | [] -> ()
    | (binding : Core_ir.binding) :: rest ->
        let passes = tail && passes_position ~rest binding ~result:block.result in
        (match binding.computation with
        | Call { callee; region = _; arguments = _; contract = _ }
        | Call_with_environment { callee; region = _; environment = _; arguments = _ } ->
            if guarded && not (Core_name.given_to_call callee) then add_edge graph root (node nodes callee)
            else if passes then add_edge graph holder (node nodes callee)
            else begin
              let site = graph.next in
              graph.next <- site + 1;
              graph.site_holders <- holder :: graph.site_holders;
              add_edge graph root site;
              add_edge graph site (node nodes callee)
            end
        | Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _ | New_ref _
        | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
        | Call_value _ | Scoped_call _ | Match _ | Decide _ | Region_block _ -> ());
        (* A body gives the binding's leaves, so it is in tail position
           where the binding passes it; a guard's leaf only decides. *)
        List.iter
          (fun ((role : Core_tree.role), nested) ->
            match role with
            | Guard | Tree_block -> calls_in graph nodes ~holder ~tail:false ~guarded:true nested
            | Body -> calls_in graph nodes ~holder ~tail:passes ~guarded nested
            | Region_body -> calls_in graph nodes ~holder ~tail:false ~guarded nested)
          (Core_tree.sub_blocks binding.computation);
        walk rest
  in
  walk block.bindings

let derive checked =
  let program = Core_check.program checked in
  let nodes =
    List.fold_left
      (fun nodes (func : Core_ir.func) ->
        Func_map.add func.name (1 + Func_map.cardinal nodes) nodes)
      Func_map.empty program.functions
  in
  let graph = { edges = []; next = 1 + Func_map.cardinal nodes; site_holders = [] } in
  List.iter (fun entry -> add_edge graph root (node nodes entry)) program.entries;
  (* Closure code is entered through a closure, which any function may
     call, so from the root: a [Fn] or a constant closure names it. *)
  List.iter
    (fun (func : Core_ir.func) ->
      match Core_check.role checked func.name with
      | Closure -> add_edge graph root (node nodes func.name)
      | Direct -> ())
    program.functions;
  List.iter
    (fun (func : Core_ir.func) ->
      calls_in graph nodes ~holder:(node nodes func.name) ~tail:true
        ~guarded:false func.body)
    program.functions;
  let successors = Array.make graph.next [] in
  List.iter
    (fun (from, target) -> successors.(from) <- target :: successors.(from))
    (List.rev graph.edges);
  let itself node = List.mem node successors.(node) in
  let loops = Array.init (1 + Func_map.cardinal nodes) itself in
  List.iteri
    (fun back holder ->
      if List.mem holder successors.(graph.next - 1 - back) then loops.(holder) <- false)
    graph.site_holders;
  let declared = List.map (fun (func : Core_ir.func) -> Some func.name) program.functions in
  let by_function = Array.of_list (None :: declared) in
  let holders =
    List.rev_map (fun holder -> by_function.(holder)) graph.site_holders |> Array.of_list
  in
  {
    nodes;
    loops;
    idom = (Dominators.of_successors successors).idom;
    functions = Array.append by_function holders;
  }

let verdict t func =
  match t.idom.(node t.nodes func) with
  | -1 -> Unreached
  | dominator when dominator = root -> Own
  | _ -> In_place

let parent t func =
  match verdict t func with
  | In_place -> t.functions.(t.idom.(node t.nodes func))
  | Own | Unreached -> None

let is_loop t func = t.loops.(node t.nodes func)
