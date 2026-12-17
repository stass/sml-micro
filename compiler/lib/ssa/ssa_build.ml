(* Construction of the SSA form.  One walk over each function's body
   fills an open block with instructions until a binding or the block's
   end gives it a terminator.  Where the walk needs a block it has not
   built yet (a join point, a switch case's subtree, a decision's
   continuation) it reserves the block's label first and fills the block
   when it gets there, so labels follow the order blocks are first named
   and two builds of one program give one listing.

   A loop function (Core_ir.func's [loop]) is built where its one call
   outside itself stands (contification): that call ends its block with a
   jump to the loop's entry block, the loop's body follows as blocks of
   the same function, its self tail calls jump back to that entry, and
   its result goes where the call's result would have gone.  The loop has
   no function of its own in the SSA program. *)

type self_tail_call = Jump_to_entry | Tail_call

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* Where a core block's result goes when the block ends: returned from
   the function (tail position), passed to a block that continues after
   a decision or a loop, or returned from a loop being built in place,
   which passes it on to [exit], where the loop's call would have given
   it.  The continuation block is reserved only when a block reaches it
   ([lazy]), so a decision whose every join body faults, or a loop that
   never ends, makes none. *)
type continuation =
  | Return_result
  | Continue of Ssa_ir.label Lazy.t
  | Leave_loop of { loop : Core_name.func; entry : Ssa_ir.label; exit : continuation }

(* The function being built: its name, the self-tail-call switch, the
   program's loop functions, the loops being built in place around the
   walk, innermost first, and its blocks by label, each filled once. *)
type fx = {
  name : Core_name.func;
  self : self_tail_call;
  loops : Core_ir.func Func_map.t;
  inside : Core_name.func list;
  blocks : Ssa_ir.block option Dynarray.t;
}

(* A block being filled: its label and parameters, and its instructions
   so far, last first. *)
type open_block = {
  label : Ssa_ir.label;
  parameters : Core_name.var list;
  mutable instructions : Ssa_ir.instruction list;
}

let reserve fx =
  Dynarray.add_last fx.blocks None;
  Dynarray.length fx.blocks - 1

let start label parameters = { label; parameters; instructions = [] }

let finish fx (block : open_block) span terminator =
  Dynarray.set fx.blocks block.label
    (Some
       ({
          parameters = block.parameters;
          instructions = List.rev block.instructions;
          terminator;
          span;
        }
         : Ssa_ir.block))

(* [gives_exactly defined result]: the operands [result] are the
   variables [defined], in their order. *)
let gives_exactly defined (result : Core_ir.operand list) =
  List.compare_lengths defined result = 0
  && List.for_all2
    (fun var (operand : Core_ir.operand) ->
      match operand with
      | Var used -> Core_name.same_var var used
      | Constant _ -> false)
    defined result

(* [end_block fx block span continuation result]: the core block's
   result goes where its continuation says. *)
let rec end_block fx block span continuation result =
  match continuation with
  | Return_result -> finish fx block span (Return result)
  | Continue label ->
      finish fx block span (Jump { target = Lazy.force label; arguments = result })
  | Leave_loop { exit; _ } -> end_block fx block span exit result

(* [in_tail continuation]: a block ending there returns from the
   function. *)
let rec in_tail = function
  | Return_result -> true
  | Continue _ -> false
  | Leave_loop { exit; _ } -> in_tail exit

(* What a call is where it stands. *)
type call_kind =
  | Back_edge of Ssa_ir.label
      (* the self tail call of the loop being built: a jump to its entry *)
  | Loop_here of Core_ir.func
      (* the one call of a loop function outside itself (Core_check):
          the loop is built in place *)
  | Tail  (* any other call in tail position *)
  | Instruction  (* any other call *)

(* [call_kind fx continuation ~last_and_exact span callee] classifies a
   call of [callee] in a block whose result goes to [continuation].  A
   call of a loop that encloses it is a back edge only as that loop's self
   tail call; any other such call no block can stand for. *)
let call_kind fx continuation ~last_and_exact span callee =
  let inside = List.exists (Core_name.same_func callee) fx.inside in
  match (Func_map.find_opt callee fx.loops, inside) with
  | None, _ -> if last_and_exact && in_tail continuation then Tail else Instruction
  | Some func, false -> Loop_here func
  | Some _, true -> (
      match continuation with
      | Leave_loop { loop; entry; exit = _ }
        when last_and_exact && Core_name.same_func loop callee ->
          Back_edge entry
      | Leave_loop _ | Return_result | Continue _ ->
          Internal_error.at span
            ("loop function " ^ Core_name.func_text callee
           ^ " is called inside itself other than as its self tail call"))

(* [tail_call fx callee arguments] is a call in tail position. *)
let tail_call fx callee arguments : Ssa_ir.terminator =
  match fx.self with
  | Jump_to_entry when Core_name.same_func callee fx.name ->
      Jump { target = 0; arguments }
  | Jump_to_entry | Tail_call -> Tail_call { callee; arguments }

(* [bindings fx block span continuation bindings result] fills [block]
   with the rest of a core block: [bindings], then [result] given to
   [continuation].  [span] locates the construct the block ends with. *)
let rec bindings fx block span continuation (rest : Core_ir.binding list)
    result =
  match rest with
  | [] -> end_block fx block span continuation result
  | binding :: rest -> (
      let span = binding.span in
      let last_and_exact =
        List.is_empty rest && gives_exactly binding.defined result
      in
      match binding.computation with
      | Call { callee; arguments } as computation -> (
          match call_kind fx continuation ~last_and_exact span callee with
          | Back_edge entry -> finish fx block span (Jump { target = entry; arguments })
          | Loop_here func ->
              end_with fx span continuation binding ~last_and_exact rest result
                (fun exit -> loop fx block span exit func arguments)
          | Tail -> finish fx block span (tail_call fx callee arguments)
          | Instruction ->
              instruction fx block span continuation binding computation rest result)
      | (Operation _ | Integer_operation _ | Convert _ | Construct _) as computation ->
          instruction fx block span continuation binding computation rest result
      | Fault fault -> finish fx block span (Fault fault)
      | Decide { joins; tree } ->
          end_with fx span continuation binding ~last_and_exact rest result
            (fun exit -> decision fx block span exit joins tree)
      | Match _ ->
          invalid_arg "Ssa_build: a match is left after match compilation")

(* [instruction fx block span continuation binding computation rest
   result]: [binding] is an instruction of [block], and the rest of the
   core block follows in it. *)
and instruction fx block span continuation (binding : Core_ir.binding)
    computation rest result =
  block.instructions <-
    { defined = binding.defined; computation; span } :: block.instructions;
  bindings fx block span continuation rest result

(* [end_with fx span continuation binding ~last_and_exact rest result
   build]: [build exit] ends the open block with [binding], a decision or
   a loop built in place, whose result goes to [exit].  [exit] is
   [continuation] when [binding] is the last of its core block and
   defines exactly its result; otherwise it is a new block with the
   leaves [binding] defines, made only if [build] reaches it, where
   [rest] follows. *)
and end_with fx span continuation (binding : Core_ir.binding)
    ~last_and_exact rest result build =
  if last_and_exact then build continuation
  else
    let label = lazy (reserve fx) in
    build (Continue label);
    if Lazy.is_val label then
      bindings fx
        (start (Lazy.force label) binding.defined)
        span continuation rest result

(* [loop fx block span exit func arguments]: [block] ends with the call of
   the loop function [func] passing [arguments], built in place: a jump
   to a new entry block with [func]'s parameters, where [func]'s body
   follows, and [func]'s result goes to [exit]. *)
and loop fx block span exit (func : Core_ir.func) arguments =
  let entry = reserve fx in
  finish fx block span (Jump { target = entry; arguments });
  bindings
    { fx with inside = func.name :: fx.inside }
    (start entry func.parameters) span
    (Leave_loop { loop = func.name; entry; exit })
    func.body.bindings func.body.result

(* [decision fx block span continuation joins tree]: [block] ends with the
   decision's tree, and each join body's result goes to [continuation]. *)
and decision fx block span continuation joins tree =
  let labels = List.map (fun (_ : Core_ir.join) -> reserve fx) joins in
  let labels = Array.of_list labels in
  finish fx block span (tree_terminator fx span labels tree);
  List.iteri
    (fun index (join : Core_ir.join) ->
      bindings fx
        (start labels.(index) join.join_parameters)
        span continuation join.join_body.bindings join.join_body.result)
    joins

and tree_terminator fx span labels (tree : Core_ir.tree) : Ssa_ir.terminator =
  match tree with
  | Jump { join; arguments } -> Jump { target = labels.(join); arguments }
  | Switch { subject; cases; default } ->
      let case (case : Core_ir.case) : Ssa_ir.case =
        match case with
        | Value_case { value; tree } ->
            Value_case { value; target = subtree fx span labels [] tree }
        | Constructor_case { constructor; fields; tree } ->
            let indexes =
              List.concat
                (List.mapi
                   (fun index field ->
                     match field with Some _ -> [ index ] | None -> [])
                   fields)
            in
            Constructor_case
              {
                constructor;
                fields = indexes;
                target =
                  subtree fx span labels (List.filter_map Fun.id fields) tree;
              }
      in
      let cases = List.map case cases in
      Switch
        {
          subject;
          cases;
          default = Option.map (subtree fx span labels []) default;
        }

(* [subtree fx span labels parameters tree] is the label an edge passing
   [parameters] reaches [tree] at: the join point's block itself for a
   jump that passes exactly what the edge passes, in its order, and
   otherwise a block of its own that ends with the tree. *)
and subtree fx span labels parameters (tree : Core_ir.tree) =
  match tree with
  | Jump { join; arguments } when gives_exactly parameters arguments ->
      labels.(join)
  | Jump _ | Switch _ ->
      let label = reserve fx in
      finish fx (start label parameters) span (tree_terminator fx span labels tree);
      label

let func self loops (func : Core_ir.func) : Ssa_ir.func =
  let fx =
    { name = func.name; self; loops; inside = []; blocks = Dynarray.create () }
  in
  let entry = start (reserve fx) func.parameters in
  bindings fx entry
    (Core_name.func_span func.name)
    Return_result func.body.bindings func.body.result;
  let blocks =
    List.map
      (function
        | Some block -> block
        | None -> invalid_arg "Ssa_build: a reserved block is never built")
      (Dynarray.to_list fx.blocks)
  in
  { name = func.name; results = func.results; blocks }

let program self checked : Ssa_ir.program =
  let program = Core_check.program checked in
  let loops, functions =
    List.partition (fun (func : Core_ir.func) -> func.loop) program.functions
  in
  let loops =
    List.fold_left
      (fun loops (loop : Core_ir.func) -> Func_map.add loop.name loop loops)
      Func_map.empty loops
  in
  { datatypes = program.datatypes; functions = List.map (func self loops) functions }
