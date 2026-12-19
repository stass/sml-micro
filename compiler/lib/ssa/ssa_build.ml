(* Construction of the SSA form.  One walk over each function's body
   fills an open block with instructions until a binding or the block's
   end gives it a terminator.  Where the walk needs a block it has not
   built yet (a join point, a switch case's subtree, a decision's
   continuation) it reserves the block's label first and fills the block
   when it gets there, so labels follow the order blocks are first named
   and two builds of one program give one listing.

   The walk covers each function the root alone dominates
   (One_continuation's [Own]).  A function with one continuation
   ([In_place]) is built where the walk first reaches a call of it
   (contification): its entry block takes its parameters, its body
   follows as blocks of the same function, every call of it is a jump to
   that entry, and its result goes where the call that first reached it
   would have given it, since every call of it returns there.  Nothing
   reaches it from anywhere else: whatever dominates it lies in the
   function being walked, and the walk meets its outermost dominator
   first (the consequence One_continuation's interface states).  It has
   no function of its own in the SSA
   program, and neither has a function that never runs.

   Once a function's blocks are built, its trivial block parameters are
   removed ([without_trivial], below the walk). *)

type self_tail_call = Jump_to_entry | Tail_call

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* Where a core block's result goes when the block ends: returned from
   the function, passed to a block that continues after a decision or a
   call built in place, or given by a function built in place to [exit],
   where the call that built it would have given it.  A block another
   block may go to once it ends (a continuation, a guard's pass and fail
   trees, a decision's join points) is reserved, and a tree built, only
   when a block reaches it ([lazy]): code that never ends (a fault, a
   decision whose every join body faults, a loop that never ends) names
   no successor, so every block built is reachable.
   A block ending at [Return_result] or [Leave] is in tail position in
   the function as written, the host or one built in place; one ending
   at [Return_result], or at a [Leave] whose exit leads to it, returns
   from the host. *)
type continuation =
  | Return_result
  | Continue of Ssa_ir.label Lazy.t
  | Leave of continuation
  | Branch of { pass : Ssa_ir.label Lazy.t; fail : Ssa_ir.label Lazy.t }
      (* a guard's: its one [bool] leaf picks [pass] or [fail] *)

(* The function being built: its name, the role of every function of the
   program (Core_check.role), the self-tail-call switch, the
   program's functions with one continuation, the entry block of each
   one built in this function so far, and its blocks by label, each
   filled once. *)
type fx = {
  name : Core_name.func;
  role : Core_name.func -> Core_check.role;
  self : self_tail_call;
  in_place : Core_ir.func Func_map.t;
  mutable entries : Ssa_ir.label Func_map.t;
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

(* [end_block fx block span continuation result]: the core block's
   result goes where its continuation says. *)
let rec end_block fx block span continuation result =
  match continuation with
  | Return_result -> finish fx block span (Return result)
  | Continue label ->
      finish fx block span (Jump { target = Lazy.force label; arguments = result })
  | Leave exit -> end_block fx block span exit result
  | Branch { pass; fail } -> (
      match result with
      | [ subject ] ->
          let pass = Lazy.force pass in
          let fail = Lazy.force fail in
          let case value target : Ssa_ir.case =
            Value_case { value = Bool value; target }
          in
          finish fx block span
            (Switch
               { subject; cases = [ case true pass; case false fail ]; default = None })
      | _ -> Internal_error.at span "a guard of other than one leaf")

(* [written_tail continuation]: a block ending there is in tail position
   in the function as written. *)
let written_tail = function
  | Return_result | Leave _ -> true
  | Continue _ | Branch _ -> false

(* [returns continuation]: a block ending there returns from the host. *)
let rec returns = function
  | Return_result -> true
  | Continue _ | Branch _ -> false
  | Leave exit -> returns exit

(* What a call is where it stands. *)
type call_kind =
  | Build_here of Core_ir.func
      (* the first call reached of a function with one continuation: it
         is built in place *)
  | Enter of Ssa_ir.label
      (* any later call of such a function, which is in tail position
         as every call but the first reached is: a jump to its entry *)
  | Tail  (* a call of a function of its own, in tail position in the
             function as written, which returns from the host *)
  | Instruction  (* any other call *)

(* [returning_tail continuation ~passes]: a call of a function built on its
   own is a tail call, in tail position in the function as written and
   returning from the host.  A call of closure code, through a function
   value or with an environment, is always such a call: closure code is
   entered from the root of One_continuation's graph, so it is never
   built in place. *)
let returning_tail continuation ~passes =
  passes && written_tail continuation && returns continuation

(* [call_kind fx continuation ~passes span callee] classifies a call of
   [callee] in a block whose result goes to [continuation]; [passes]
   says the call passes on its block's position
   (One_continuation.passes_position).  Every call of a function with one
   continuation but the first reached returns to it as that first did,
   so it is in tail position in a function built in this host: anything
   else is a call One_continuation would have counted as a second
   continuation. *)
let call_kind fx continuation ~passes span callee =
  let tail = passes && written_tail continuation in
  match (Func_map.find_opt callee fx.in_place, Func_map.find_opt callee fx.entries) with
  | None, _ -> if returning_tail continuation ~passes then Tail else Instruction
  | Some func, None -> Build_here func
  | Some _, Some entry ->
      if tail then Enter entry
      else
        Internal_error.at span
          ("a second continuation of " ^ Core_name.func_text callee
         ^ ", which has one")

(* [tail_call fx callee arguments] is a call of a function of its own in
   tail position that returns from the host. *)
let tail_call fx callee arguments : Ssa_ir.terminator =
  match fx.self with
  | Jump_to_entry when Core_name.same_func callee fx.name ->
      Jump { target = 0; arguments }
  | Jump_to_entry | Tail_call -> Tail_call { callee; arguments }

(* [sure_joins tree] are the join points [tree] reaches on a path that
   passes no guard: the tree's switches go to every case, so building the
   tree jumps to each of them, while a guard may never give its result. *)
let rec sure_joins (tree : Core_ir.tree) =
  match tree with
  | Jump { join; _ } -> [ join ]
  | Switch { cases; default; _ } ->
      List.concat_map
        (fun (case : Core_ir.case) ->
          match case with
          | Value_case { tree; _ } | Constructor_case { tree; _ } -> sure_joins tree)
        cases
      @ Option.fold ~none:[] ~some:sure_joins default
  | Guard _ -> []

(* [bindings fx block span continuation bindings result] fills [block]
   with the rest of a core block: [bindings], then [result] given to
   [continuation].  [span] locates the construct the block ends with. *)
let rec bindings fx block span continuation (rest : Core_ir.binding list)
    result =
  match rest with
  | [] -> end_block fx block span continuation result
  | binding :: rest -> (
      let span = binding.span in
      let passes = One_continuation.passes_position ~rest binding ~result in
      match binding.computation with
      | Call { callee; arguments } as computation -> (
          (match fx.role callee with
          | Direct -> ()
          | Closure ->
              Internal_error.at span
                ("a plain call of " ^ Core_name.func_text callee
               ^ ", which is closure code"));
          match call_kind fx continuation ~passes span callee with
          | Enter entry -> finish fx block span (Jump { target = entry; arguments })
          | Build_here func ->
              end_with fx span continuation binding ~passes rest result
                (fun exit -> in_place fx block span exit func arguments)
          | Tail -> finish fx block span (tail_call fx callee arguments)
          | Instruction ->
              instruction fx block span continuation binding computation rest result)
      | ( Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _
        | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _ ) as computation ->
          instruction fx block span continuation binding computation rest result
      | Fault fault -> finish fx block span (Fault fault)
      | Decide { joins; tree } ->
          end_with fx span continuation binding ~passes rest result
            (fun exit -> decision fx block span exit joins tree)
      | Fn _ as computation ->
          instruction fx block span continuation binding computation rest result
      | Call_value { callee; arguments } as computation ->
          if returning_tail continuation ~passes then
            finish fx block span (Tail_call_value { callee; arguments })
          else instruction fx block span continuation binding computation rest result
      | Call_with_environment { callee; environment; arguments } as computation ->
          if returning_tail continuation ~passes then
            finish fx block span
              (Tail_call_with_environment { callee; environment; arguments })
          else instruction fx block span continuation binding computation rest result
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

(* [end_with fx span continuation binding ~passes rest result build]:
   [build exit] ends the open block with [binding], a decision or a call
   built in place, whose result goes to [exit].  [exit] is
   [continuation] when [binding] passes on its block's position;
   otherwise it is a new block with the leaves [binding] defines, made
   only if [build] reaches it, where [rest] follows. *)
and end_with fx span continuation (binding : Core_ir.binding) ~passes rest
    result build =
  if passes then build continuation
  else
    let label = lazy (reserve fx) in
    build (Continue label);
    if Lazy.is_val label then
      bindings fx
        (start (Lazy.force label) binding.defined)
        span continuation rest result

(* [in_place fx block span exit func arguments]: [block] ends with the
   first call reached of [func], a function with one continuation,
   passing [arguments]: a jump to a new entry block with [func]'s
   parameters, where [func]'s body follows, and [func]'s result goes to
   [exit]. *)
and in_place fx block span exit (func : Core_ir.func) arguments =
  let entry = reserve fx in
  fx.entries <- Func_map.add func.name entry fx.entries;
  finish fx block span (Jump { target = entry; arguments });
  bindings fx (start entry func.parameters) span (Leave exit)
    func.body.bindings func.body.result

(* [decision fx block span continuation joins tree]: [block] ends with the
   decision's tree, and the body of each join point the tree reaches gets
   a block, whose result goes to [continuation].  The join points the
   tree surely reaches ([sure_joins]) are reserved first, in join order;
   any other is reserved when a guard's pass or fail tree first jumps
   there, so one reached only past a guard that faults gets none.  The
   whole tree, every guard's pass and fail trees within it included, is
   built before the loop over the join points, so the join points reached
   are known by then. *)
and decision fx block span continuation joins tree =
  let labels = Array.of_list (List.map (fun (_ : Core_ir.join) -> lazy (reserve fx)) joins) in
  let sure = sure_joins tree in
  Array.iteri
    (fun index label -> if List.mem index sure then ignore (Lazy.force label : Ssa_ir.label))
    labels;
  end_with_tree fx block span labels tree;
  List.iteri
    (fun index (join : Core_ir.join) ->
      if Lazy.is_val labels.(index) then
        bindings fx
          (start (Lazy.force labels.(index)) join.join_parameters)
          span continuation join.join_body.bindings join.join_body.result)
    joins

(* [end_with_tree fx block span labels tree]: [block] ends with [tree]; a
   guard's instructions go in [block], and its result picks the block of
   its pass or of its fail tree, each built when the guard's code first
   gives its result. *)
and end_with_tree fx block span labels (tree : Core_ir.tree) =
  match tree with
  | Jump { join; arguments } ->
      finish fx block span (Jump { target = Lazy.force labels.(join); arguments })
  | Switch { subject; cases; default } ->
      finish fx block span (switch fx span labels subject cases default)
  | Guard { guard; pass; fail } ->
      let pass = lazy (subtree fx span labels [] pass) in
      let fail = lazy (subtree fx span labels [] fail) in
      bindings fx block span (Branch { pass; fail }) guard.bindings guard.result

and switch fx span labels subject cases default : Ssa_ir.terminator =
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
  | Jump { join; arguments }
    when One_continuation.gives_exactly parameters arguments ->
      Lazy.force labels.(join)
  | Jump _ | Switch _ | Guard _ ->
      let label = reserve fx in
      end_with_tree fx (start label parameters) span labels tree;
      label

(* Trivial parameters (design 8, "Construction").  A block parameter
   whose incoming operands, other than itself, are one operand is a
   second name of that operand: a loop's variable passed back unchanged,
   a join point passed the operand its variable is bound to, a
   continuation reached by one join body.  Once a function's blocks are
   built, [without_trivial] collects each candidate parameter's incoming
   operands, finds the trivial ones with a work list that rechecks a
   parameter when one it receives is removed, so a chain of nested loops
   resolves to its first operand, and rewrites the blocks once: a removed
   parameter leaves its block's parameters and every jump's arguments,
   and each use names the operand it stood for.  The entry's parameters
   are the function's and a switch's target is passed nothing or the
   payload reads, so neither is a candidate. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Label_set = Set.Make (Int)

let rec same_constant (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b ->
      Core_type.equal (Core_type.Integer a.integer) (Core_type.Integer b.integer)
      && Exact.equal a.value b.value
  | Float a, Float b ->
      Float_pattern.format a = Float_pattern.format b
      && Int64.equal (Float_pattern.bits a) (Float_pattern.bits b)
  | Bool a, Bool b -> Bool.equal a b
  | Char a, Char b -> Source_text.compare_character a b = 0
  | Constructed a, Constructed b ->
      Core_type.same_datatype a.constructor.datatype b.constructor.datatype
      && Int.equal a.constructor.index b.constructor.index
      && List.equal same_constant a.payload b.payload
  | Object a, Object b -> Int.equal a.object_id b.object_id
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ -> false

let same_operand (a : Core_ir.operand) (b : Core_ir.operand) =
  match (a, b) with
  | Var a, Var b -> Core_name.same_var a b
  | Constant a, Constant b -> same_constant a b
  | (Var _ | Constant _), _ -> false

(* [resolve removed operand] is the operand [operand] names once every
   removed parameter is replaced by the operand it stood for.  A parameter
   is removed in favor of an operand that is not removed at that moment,
   so the chain ends. *)
let rec resolve removed (operand : Core_ir.operand) =
  match operand with
  | Constant _ -> operand
  | Var var -> (
      match Var_map.find_opt var removed with
      | None -> operand
      | Some named -> resolve removed named)

(* What the edges into a block pass one of its parameters, besides the
   parameter itself: one operand, or none or several. *)
type sources = One_source of Core_ir.operand | Not_one_source

let not_one_or first rest =
  if List.for_all (same_operand first) rest then One_source first else Not_one_source

let sources removed parameter operands =
  let others =
    List.filter
      (fun operand -> not (same_operand operand (Var parameter)))
      (List.map (resolve removed) operands)
  in
  match others with
  | [] -> Not_one_source
  | first :: rest -> not_one_or first rest

(* The edges into a function's candidate parameters: the operands each
   is passed, in no particular order; the candidates each variable is
   passed to; and the candidates in label order. *)
type edges = {
  incoming : Core_ir.operand list Var_map.t;
  receivers : Core_name.var list Var_map.t;
  candidates : Core_name.var list;
}

let case_target (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } | Constructor_case { target; _ } -> target

(* [switch_targets blocks] are the labels a switch goes to.  A
   constructor case's target reads its parameters from the payload; a
   value case's and a default's take none; so none is a candidate. *)
let switch_targets (blocks : Ssa_ir.block array) =
  Array.fold_left
    (fun targets (block : Ssa_ir.block) ->
      match block.terminator with
      | Switch { cases; default; _ } ->
          Label_set.union targets
            (Label_set.of_list (Option.to_list default @ List.map case_target cases))
      | Jump _ | Return _ | Tail_call _ | Tail_call_with_environment _
      | Tail_call_value _ | Fault _ ->
          targets)
    Label_set.empty blocks

(* [passed_to blocks span target arguments] pairs the parameters of the
   block [target] with the [arguments] a jump passes them. *)
let passed_to (blocks : Ssa_ir.block array) span target arguments =
  if target < 0 || target >= Array.length blocks then
    Internal_error.at span "a jump to a block the function does not have"
  else
    let parameters = blocks.(target).parameters in
    if List.compare_lengths parameters arguments <> 0 then
      Internal_error.at span "a jump passes a block other than its parameters"
    else List.combine parameters arguments

let add_to key value map =
  Var_map.update key
    (fun values -> Some (value :: Option.value values ~default:[]))
    map

(* [add_edge edges (parameter, operand)]: a jump passes [parameter]
   [operand]. *)
let add_edge edges (parameter, (operand : Core_ir.operand)) =
  let receivers =
    match operand with
    | Var var -> add_to var parameter edges.receivers
    | Constant _ -> edges.receivers
  in
  { edges with incoming = add_to parameter operand edges.incoming; receivers }

let edges (blocks : Ssa_ir.block array) =
  let excluded = Label_set.add 0 (switch_targets blocks) in
  let candidates =
    List.concat
      (List.mapi
         (fun label (block : Ssa_ir.block) ->
           if Label_set.mem label excluded then [] else block.parameters)
         (Array.to_list blocks))
  in
  let add_jump edges (block : Ssa_ir.block) =
    match block.terminator with
    | Jump { target; arguments } when not (Label_set.mem target excluded) ->
        List.fold_left add_edge edges (passed_to blocks block.span target arguments)
    | Jump _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        edges
  in
  Array.fold_left add_jump
    { incoming = Var_map.empty; receivers = Var_map.empty; candidates }
    blocks

(* [removals edges] maps each trivial candidate to the operand it stands
   for, resolved.  A candidate is checked once, then again whenever a
   parameter it receives is removed; the candidates a removed parameter
   was passed to are passed what it stood for from then on, so a later
   removal of that operand rechecks them too. *)
let removals edges =
  let removed = ref Var_map.empty in
  let receivers = ref edges.receivers in
  let receivers_of var = Option.value (Var_map.find_opt var !receivers) ~default:[] in
  let queue = Queue.of_seq (List.to_seq edges.candidates) in
  let remove parameter (operand : Core_ir.operand) =
    removed := Var_map.add parameter operand !removed;
    let reached = receivers_of parameter in
    List.iter (fun receiver -> Queue.add receiver queue) reached;
    match operand with
    | Var var -> receivers := Var_map.add var (reached @ receivers_of var) !receivers
    | Constant _ -> ()
  in
  let check parameter =
    let operands = Option.value (Var_map.find_opt parameter edges.incoming) ~default:[] in
    match sources !removed parameter operands with
    | One_source operand -> remove parameter operand
    | Not_one_source -> ()
  in
  while not (Queue.is_empty queue) do
    let parameter = Queue.take queue in
    if not (Var_map.mem parameter !removed) then check parameter
  done;
  Var_map.map (resolve !removed) !removed

(* [computation_operands f computation] is [computation] with each operand
   replaced by [f] of it. *)
let computation_operands f (computation : Core_ir.computation) : Core_ir.computation =
  match computation with
  | Operation operation ->
      Operation { operation with left = f operation.left; right = f operation.right }
  | Integer_operation operation ->
      Integer_operation
        { operation with left = f operation.left; right = f operation.right }
  | Convert convert -> Convert { convert with operand = f convert.operand }
  | Call call -> Call { call with arguments = List.map f call.arguments }
  | Construct construct -> Construct { construct with payload = List.map f construct.payload }
  | New_ref contents -> New_ref (List.map f contents)
  | Read_ref read -> Read_ref { read with ref = f read.ref }
  | Write_ref write -> Write_ref { write with ref = f write.ref; value = f write.value }
  | New_array { length; initial } -> New_array { length = f length; initial = List.map f initial }
  | New_zeroed_array zeroed -> New_zeroed_array { zeroed with length = f zeroed.length }
  | Freeze array -> Freeze (f array)
  | Read_element { indexed; index } -> Read_element { indexed = f indexed; index = f index }
  | Write_element { array; index; value } ->
      Write_element { array = f array; index = f index; value = List.map f value }
  | Length indexed -> Length (f indexed)
  | Fn fn -> Fn { fn with captures = List.map f fn.captures }
  | Call_value { callee; arguments } ->
      Call_value { callee = f callee; arguments = List.map f arguments }
  | Call_with_environment call ->
      Call_with_environment
        {
          call with
          environment = f call.environment;
          arguments = List.map f call.arguments;
        }
  | Fault _ | Match _ | Decide _ ->
      (* never an instruction construction makes *)
      computation

(* [rewritten blocks removed] are [blocks] without the parameters
   [removed] maps, each use naming the operand it stood for. *)
let rewritten (blocks : Ssa_ir.block array) removed =
  let operand (operand : Core_ir.operand) : Core_ir.operand =
    match operand with
    | Constant _ -> operand
    | Var var -> Option.value (Var_map.find_opt var removed) ~default:operand
  in
  let kept var = not (Var_map.mem var removed) in
  let terminator span (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
    match terminator with
    | Jump { target; arguments } ->
        Jump
          {
            target;
            arguments =
              List.filter_map
                (fun (parameter, argument) ->
                  if kept parameter then Some (operand argument) else None)
                (passed_to blocks span target arguments);
          }
    | Switch switch -> Switch { switch with subject = operand switch.subject }
    | Return results -> Return (List.map operand results)
    | Tail_call call -> Tail_call { call with arguments = List.map operand call.arguments }
    | Tail_call_with_environment call ->
        Tail_call_with_environment
          {
            call with
            environment = operand call.environment;
            arguments = List.map operand call.arguments;
          }
    | Tail_call_value { callee; arguments } ->
        Tail_call_value { callee = operand callee; arguments = List.map operand arguments }
    | Fault _ -> terminator
  in
  let instruction (instruction : Ssa_ir.instruction) =
    { instruction with computation = computation_operands operand instruction.computation }
  in
  List.map
    (fun (block : Ssa_ir.block) ->
      {
        block with
        parameters = List.filter kept block.parameters;
        instructions = List.map instruction block.instructions;
        terminator = terminator block.span block.terminator;
      })
    (Array.to_list blocks)

(* [without_trivial blocks] are a function's [blocks] without their
   trivial parameters. *)
let without_trivial blocks =
  let blocks = Array.of_list blocks in
  rewritten blocks (removals (edges blocks))

(* [entry_role role func]: [func]'s role in the SSA program and its entry
   block's parameters.  Closure code takes its own parameters there and
   reads its captured ones from its closure. *)
let entry_role (role : Core_check.role) (func : Core_ir.func) =
  match role with
  | Direct -> (Ssa_ir.Direct, func.parameters)
  | Closure -> (
      match Core_check.split_by_capture func func.parameters with
      | Some (own, captured) ->
          (Ssa_ir.Closure { captures = List.concat captured }, own)
      | None ->
          Internal_error.at
            (Core_name.func_span func.name)
            "a function with fewer parameters than its captures' leaves")

let func self role in_place (func : Core_ir.func) : Ssa_ir.func =
  let fx =
    {
      name = func.name;
      role;
      self;
      in_place;
      entries = Func_map.empty;
      blocks = Dynarray.create ();
    }
  in
  let ssa_role, parameters = entry_role (role func.name) func in
  let entry = start (reserve fx) parameters in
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
  {
    name = func.name;
    role = ssa_role;
    results = func.results;
    blocks = without_trivial blocks;
  }

let program self checked : Ssa_ir.program =
  let program = Core_check.program checked in
  let continuations = One_continuation.derive checked in
  let verdict (func : Core_ir.func) =
    One_continuation.verdict continuations func.name
  in
  let in_place =
    List.fold_left
      (fun in_place (func : Core_ir.func) ->
        match verdict func with
        | In_place -> Func_map.add func.name func in_place
        | Own | Unreached -> in_place)
      Func_map.empty program.functions
  in
  let own (func : Core_ir.func) =
    match verdict func with Own -> true | In_place | Unreached -> false
  in
  {
    datatypes = program.datatypes;
    functions =
      List.map
        (func self (Core_check.role checked) in_place)
        (List.filter own program.functions);
    objects = program.objects;
  }
