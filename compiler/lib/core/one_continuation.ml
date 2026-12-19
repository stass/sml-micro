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

type t = { nodes : int Func_map.t; idom : int array }

let root = 0

(* The edges found so far, each as (from, to), and the next free node. *)
type graph = { mutable edges : (int * int) list; mutable next : int }

let add_edge graph from target = graph.edges <- (from, target) :: graph.edges

let node nodes callee =
  match Func_map.find_opt callee nodes with
  | Some node -> node
  | None -> invalid_arg "One_continuation: a call of a function the program does not declare"

(* [calls_in graph nodes ~holder ~tail ~guarded block] adds the edges of
   the calls in [block], a block of the function at node [holder], in
   tail position when [tail].  [guarded] when [block] lies in a guard,
   of a match or, after match compilation, of a decision: match
   compilation copies a guard onto each path that reaches its rule, so a
   call there may be made from several places, and its callee is entered
   from the root, as a function of its own, before match compilation and
   after it.  So match compilation changes no verdict, and the verdict on
   the limits of a call, taken before it, holds for every copy. *)
let rec calls_in graph nodes ~holder ~tail ~guarded (block : Core_ir.block) =
  let rec walk = function
    | [] -> ()
    | (binding : Core_ir.binding) :: rest ->
        let passes = tail && passes_position ~rest binding ~result:block.result in
        (match binding.computation with
        | Call { callee; arguments = _ }
        | Call_with_environment { callee; environment = _; arguments = _ } ->
            if guarded then add_edge graph root (node nodes callee)
            else if passes then add_edge graph holder (node nodes callee)
            else begin
              let site = graph.next in
              graph.next <- site + 1;
              add_edge graph root site;
              add_edge graph site (node nodes callee)
            end
        | Match { rules; subjects = _ } ->
            List.iter
              (fun (rule : Core_ir.rule) ->
                Option.iter
                  (calls_in graph nodes ~holder ~tail:false ~guarded:true)
                  rule.guard;
                calls_in graph nodes ~holder ~tail:passes ~guarded rule.body)
              rules
        | Decide { joins; tree } ->
            List.iter
              (calls_in graph nodes ~holder ~tail:false ~guarded:true)
              (Core_tree.guards tree);
            List.iter
              (fun (join : Core_ir.join) ->
                calls_in graph nodes ~holder ~tail:passes ~guarded join.join_body)
              joins
        | Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _ | New_ref _
        | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Call_value _ -> ());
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
  let graph = { edges = []; next = 1 + Func_map.cardinal nodes } in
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
  { nodes; idom = (Dominators.of_successors successors).idom }

let verdict t func =
  match t.idom.(node t.nodes func) with
  | -1 -> Unreached
  | dominator when dominator = root -> Own
  | _ -> In_place
