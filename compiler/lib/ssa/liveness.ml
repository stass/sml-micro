(* Liveness: what is live at each point of a function (see the interface),
   by backward dataflow over the blocks to a fixed point, then the live
   set after each instruction. *)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

type t = {
  entry : Var_set.t array;
  out : Var_set.t array;
  after : Var_set.t array array;
}

let vars operands =
  List.filter_map
    (fun (operand : Core_ir.operand) ->
      match operand with Var var -> Some var | Constant _ -> None)
    operands

let var_set operands = Var_set.of_list (vars operands)

(* [operands span ~parameters operation]: what [operation] reads, in an
   instruction of the block whose parameters are [parameters], which a
   leave gives. *)
let operands span ~parameters (operation : Ssa_ir.operation) =
  match operation with
  | Load_field { subject; constructor = _; field = _ }
  | Read_flat { subject; constructor = _; field = _ } ->
      [ Core_ir.Var subject ]
  | Write_flat { subject; constructor = _; field = _; value } -> [ Core_ir.Var subject; value ]
  | Enter_region { region = _; limit } -> Core_tree.limit_operands limit
  | Leave_region { region = _ } -> List.map (fun var -> Core_ir.Var var) parameters
  | Compute computation -> (
  match computation with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      [ left; right ]
  | Convert { operand; _ } | Reverse_bytes { operand; _ } | Check_field { operand; _ } ->
      [ operand ]
  | Load_window { owner; offset; _ } -> [ owner; offset ]
  | Build build -> Core_ir.build_operands build
  | Build_step step -> Core_ir.build_step_operands step
  | Message_step step -> Core_ir.message_step_operands step
  | Call _ | Call_value _ | Call_with_environment _ ->
      Select.window_operands (Option.get (Select.call_window operation))
  | Fn { captures; _ } -> captures
  | Construct { payload; _ } -> payload
  | New_ref { contents; _ } -> contents
  | Read_ref { ref; _ } -> [ ref ]
  | Write_ref { ref; value; _ } -> [ ref; value ]
  | New_array { length; initial; placement = _ } -> length :: initial
  | New_zeroed_array { length; _ } -> [ length ]
  | Freeze array -> [ array ]
  | Read_element { indexed; index; addend = _ } -> [ indexed; index ]
  | Write_element { array; index; addend = _; value } -> array :: index :: value
  | Length indexed -> [ indexed ]
  | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      Internal_error.at span
        "liveness met an instruction that is not a leaf computation")

let passed_by_exits (blocks : Ssa_ir.block array) =
  Array.fold_left
    (fun passed (block : Ssa_ir.block) ->
      match block.terminator with
      | Exit { target = _; arguments } -> Var_set.union passed (var_set arguments)
      | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          passed)
    Var_set.empty blocks

let case_target (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } | Constructor_case { target; _ } -> target

let successors (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; _ } | Exit { target; _ } -> [ target ]
  | Switch { cases; default; _ } ->
      List.map case_target cases @ Option.to_list default
  | Compare_branch { holds; fails; _ } -> [ holds; fails ]
  | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> []

(* Blocks in reverse postorder from the entry, so a block follows its
   dominator.  The order follows every edge a terminator names, so every
   block of the function is in it and gets its slots, even a case's block
   that a switch whose case is known never goes to; liveness follows only
   the edges the code can take (Select.flow). *)
let reverse_postorder (blocks : Ssa_ir.block array) =
  let seen = Array.make (Array.length blocks) false in
  let order = ref [] in
  let rec visit label =
    if not seen.(label) then begin
      seen.(label) <- true;
      List.iter visit (successors blocks.(label).terminator);
      order := label :: !order
    end
  in
  visit 0;
  !order

(* Liveness *)

(* [terminator_uses blocks entry flow terminator]: the variables
   [terminator] reads, given what is live on entry to each block
   ([entry]) and its [flow]: what that says it reads.  A jump
   reads an argument only where the parameter it is passed to is live
   there: passed to a dead parameter, the argument is moved nowhere, so
   it is no use: a value used last by such a jump is dead before it, so
   no root map after its last real use lists it.  Liveness is the
   least solution, so a parameter a loop only passes back to itself is
   dead. *)
let terminator_uses (blocks : Ssa_ir.block array) entry (flow : Select.flow)
    (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; arguments } | Exit { target; arguments } ->
      var_set
        (List.concat
           (List.map2
              (fun parameter argument ->
                if Var_set.mem parameter entry.(target) then [ argument ] else [])
              blocks.(target).parameters arguments))
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Switch _
  | Compare_branch _ | Return _ | Fault _ ->
      var_set flow.reads

let live_before_terminator blocks entry flow (block : Ssa_ir.block) live_out =
  Var_set.union live_out (terminator_uses blocks entry flow block.terminator)

(* The live sets after each instruction of [block], given what is live
   on entry to each block and after [block]'s terminator. *)
let live_after_instructions blocks entry flow (block : Ssa_ir.block) live_out =
  let instructions = Array.of_list block.instructions in
  let after = Array.make (Array.length instructions) Var_set.empty in
  let live = ref (live_before_terminator blocks entry flow block live_out) in
  for index = Array.length instructions - 1 downto 0 do
    let instruction = instructions.(index) in
    after.(index) <- !live;
    live :=
      Var_set.union
        (var_set
           (operands (Place.span instruction.place) ~parameters:block.parameters instruction.operation))
        (Var_set.diff !live (Var_set.of_list instruction.defined))
  done;
  (after, !live)

let fixed_point (flows : Select.flow array) (blocks : Ssa_ir.block array) order =
  let count = Array.length blocks in
  let entry = Array.make count Var_set.empty in
  let out = Array.make count Var_set.empty in
  let changed = ref true in
  let postorder = List.rev order in
  while !changed do
    changed := false;
    List.iter
      (fun label ->
        let block = blocks.(label) in
        let live_out =
          List.fold_left
            (fun live target ->
              Var_set.union live
                (Var_set.diff entry.(target)
                   (Var_set.of_list blocks.(target).parameters)))
            Var_set.empty
            flows.(label).targets
        in
        let live_in = snd (live_after_instructions blocks entry flows.(label) block live_out) in
        if not (Var_set.equal live_out out.(label) && Var_set.equal live_in entry.(label))
        then begin
          changed := true;
          out.(label) <- live_out;
          entry.(label) <- live_in
        end)
      postorder
  done;
  (entry, out)

let of_flows flows blocks =
  let entry, out = fixed_point flows blocks (reverse_postorder blocks) in
  let after =
    Array.mapi
      (fun label block ->
        fst (live_after_instructions blocks entry flows.(label) block out.(label)))
      blocks
  in
  { entry; out; after }

let of_blocks layout ~constructor_of blocks =
  let parameters target = blocks.(target).Ssa_ir.parameters in
  let flow (block : Ssa_ir.block) =
    Select.flow layout ~constructor_of ~parameters block.terminator
  in
  of_flows (Array.map flow blocks) blocks

let of_named_edges blocks =
  let flow (block : Ssa_ir.block) =
    {
      Select.targets = successors block.terminator;
      reads = Ssa_operands.of_terminator block.terminator;
    }
  in
  of_flows (Array.map flow blocks) blocks
