(* Construction of the SSA form.  One walk over each function's body
   fills an open block with instructions until a binding or the block's
   end gives it a terminator.  Where the walk needs a block it has not
   built yet (a join point, a switch case's subtree, a decision's
   continuation) it reserves the block's label first and fills the block
   when it gets there, so labels follow the order blocks are first named
   and two builds of one program give one listing. *)

type self_tail_call = Jump_to_entry | Tail_call

(* Where a core block's result goes when the block ends: returned from
   the function (tail position), or passed to a block that continues
   after a decision.  The continuation block is reserved only when a
   join body reaches it ([lazy]), so a decision whose every join body
   faults makes none. *)
type continuation = Return_result | Continue of Ssa_ir.label Lazy.t

(* The function being built: its name, the self-tail-call switch, and its
   blocks by label, each filled once. *)
type fx = {
  name : Core_name.func;
  self : self_tail_call;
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
let end_block fx block span continuation result =
  match continuation with
  | Return_result -> finish fx block span (Return result)
  | Continue label ->
      finish fx block span (Jump { target = Lazy.force label; arguments = result })

let in_tail = function Return_result -> true | Continue _ -> false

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
      | Call { callee; arguments } when last_and_exact && in_tail continuation
        ->
          finish fx block span (tail_call fx callee arguments)
      | ( Operation _ | Integer_operation _ | Convert _ | Call _
        | Construct _ ) as computation ->
          block.instructions <-
            { defined = binding.defined; computation; span }
            :: block.instructions;
          bindings fx block span continuation rest result
      | Fault fault -> finish fx block span (Fault fault)
      | Decide { joins; tree } when last_and_exact ->
          decision fx block span continuation joins tree
      | Decide { joins; tree } ->
          let label = lazy (reserve fx) in
          decision fx block span (Continue label) joins tree;
          if Lazy.is_val label then
            bindings fx
              (start (Lazy.force label) binding.defined)
              span continuation rest result
      | Match _ ->
          invalid_arg "Ssa_build: a match is left after match compilation")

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

let func self (func : Core_ir.func) : Ssa_ir.func =
  let fx = { name = func.name; self; blocks = Dynarray.create () } in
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
  {
    datatypes = program.datatypes;
    functions = List.map (func self) program.functions;
  }
