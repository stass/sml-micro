(* Trivial_parameters: a function's blocks without their trivial
   parameters (see the interface).

   [removed] collects each candidate parameter's
   incoming operands, finds the trivial ones with a work list that rechecks a
   parameter when one it receives is removed, so a chain of nested loops
   resolves to its first operand, and rewrites the blocks once: a removed
   parameter leaves its block's parameters and every jump's arguments, and
   each use names the operand it stood for.  The entry's parameters are the
   function's, a switch's target is passed nothing or the payload reads,
   and an exit's target is passed what the exit passes, which no pass may
   change, so none is a candidate; nor is a value an exit passes, whose use
   there no pass may rewrite. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Label_set = Set.Make (Int)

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
  if List.for_all (Core_tree.same_operand first) rest then One_source first else Not_one_source

let sources removed parameter operands =
  let others =
    List.filter
      (fun operand -> not (Core_tree.same_operand operand (Var parameter)))
      (List.map (resolve removed) operands)
  in
  match others with
  | [] -> Not_one_source
  | first :: rest -> not_one_or first rest

(* The edges into a function's candidate parameters: the operands each
   is passed, in no particular order; the candidates each variable is
   passed to, the only parameters that a removal rechecks; and the
   candidates in label order. *)
type edges = {
  incoming : Core_ir.operand list Var_map.t;
  receivers : Core_name.var list Var_map.t;
  candidates : Core_name.var list;
}

let case_target (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } | Constructor_case { target; _ } -> target

(* [fixed_targets blocks] are the labels a switch or an exit goes to.  A
   constructor case's target reads its parameters from the payload; a
   value case's and a default's take none; so none is a candidate.  The
   block an exit goes to, which leaves a region, is entered only by exits
   (Ssa_check holds it), and an exit's arguments are sealed: no pass can
   drop one or change what it passes, so that block's parameters must be
   kept.  The values the exits pass are [pinned] for the same reason:
   removing one would leave a use in an exit naming it.  Both follow from
   the exit's type, and a pass that got either wrong would be refused by
   Ssa_check (a count that differs, or a name with no definition). *)
let fixed_targets (blocks : Ssa_ir.block array) =
  Array.fold_left
    (fun (targets, pinned) (block : Ssa_ir.block) ->
      match block.terminator with
      | Switch { cases; default; _ } ->
          ( Label_set.union targets
              (Label_set.of_list (Option.to_list default @ List.map case_target cases)),
            pinned )
      | Compare_branch { holds; fails; _ } ->
          (Label_set.union targets (Label_set.of_list [ holds; fails ]), pinned)
      | Exit { target; arguments } ->
          let passed =
            List.filter_map
              (fun (operand : Core_ir.operand) ->
                match operand with Var var -> Some var | Constant _ -> None)
              arguments
          in
          (Label_set.add target targets, Var_set.union (Var_set.of_list passed) pinned)
      | Jump _ | Return _ | Tail_call _ | Tail_call_with_environment _
      | Tail_call_value _ | Fault _ ->
          (targets, pinned))
    (Label_set.empty, Var_set.empty) blocks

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

(* The objects that a load or a store of a field names, which stay variables: a
   constant could stand for one only in code that never runs. *)
let field_objects (blocks : Ssa_ir.block array) =
  let add objects (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Load_field { subject; _ } | Read_flat { subject; _ } | Write_flat { subject; _ } ->
        Var_set.add subject objects
    | Compute _ | Enter_region _ | Leave_region _ -> objects
  in
  Array.fold_left
    (fun objects (block : Ssa_ir.block) -> List.fold_left add objects block.instructions)
    Var_set.empty blocks

let edges (blocks : Ssa_ir.block array) =
  let targets, pinned = fixed_targets blocks in
  let excluded = Label_set.add 0 targets in
  let removable parameter = not (Var_set.mem parameter pinned) in
  let candidates =
    List.concat
      (List.mapi
         (fun label (block : Ssa_ir.block) ->
           if Label_set.mem label excluded then []
           else List.filter removable block.parameters)
         (Array.to_list blocks))
  in
  let add_jump edges (block : Ssa_ir.block) =
    match block.terminator with
    | Jump { target; arguments } when not (Label_set.mem target excluded) ->
        passed_to blocks (Place.span block.place) target arguments
        |> List.filter (fun (parameter, _) -> removable parameter)
        |> List.fold_left add_edge edges
    | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _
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
   removal of that operand rechecks them too.  No constant takes the place of one
   of [objects], nor of what stands for one. *)
let removals objects edges =
  let removed = ref Var_map.empty in
  let objects = ref objects in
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
    | One_source (Constant _) when Var_set.mem parameter !objects -> ()
    | One_source (Constant _ as operand) -> remove parameter operand
    | One_source (Var var as operand) ->
        if Var_set.mem parameter !objects then objects := Var_set.add var !objects;
        remove parameter operand
    | Not_one_source -> ()
  in
  while not (Queue.is_empty queue) do
    let parameter = Queue.take queue in
    if not (Var_map.mem parameter !removed) then check parameter
  done;
  Var_map.map (resolve !removed) !removed

(* [rewritten blocks removed] are [blocks] without the parameters
   [removed] maps, each use naming the operand it stood for. *)
let rewritten (blocks : Ssa_ir.block array) removed =
  let operand (operand : Core_ir.operand) : Core_ir.operand =
    match operand with
    | Constant _ -> operand
    | Var var -> Option.value (Var_map.find_opt var removed) ~default:operand
  in
  let kept var = not (Var_map.mem var removed) in
  let terminator span (terminator : Ssa_ir.terminator) =
    let kept_arguments : Ssa_ir.terminator =
      match terminator with
      | Jump { target; arguments } ->
          Jump
            {
              target;
              arguments =
                List.filter_map
                  (fun (parameter, argument) -> if kept parameter then Some argument else None)
                  (passed_to blocks span target arguments);
            }
      | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
      | Tail_call_value _ | Exit _ | Fault _ ->
          terminator
    in
    Ssa_operands.terminator operand kept_arguments
  in
  List.map
    (fun (block : Ssa_ir.block) ->
      {
        block with
        parameters = List.filter kept block.parameters;
        instructions = List.map (Ssa_operands.instruction operand) block.instructions;
        terminator = terminator (Place.span block.place) block.terminator;
      })
    (Array.to_list blocks)

(* [removed blocks] are a function's [blocks] without their
   trivial parameters. *)
let removed blocks =
  let blocks = Array.of_list blocks in
  rewritten blocks (removals (field_objects blocks) (edges blocks))
