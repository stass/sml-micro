(* Local_refs: the refs that never leave their function, as plain values (see
   the interface).

   Per function: find the local refs; find the blocks where each leaf of one
   is a parameter, those where paths that wrote it join and that read it
   later; walk the dominator tree with the value each leaf holds; and drop the
   parameters that every path passes the same value.  A ref is made in a block
   that dominates its every use, so wherever a leaf is read, or passed to a
   join, every path has given it a value. *)

type switch = Hold_values | Keep_refs

module Var_set = Liveness.Var_set
module Label_set = Set.Make (Int)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* A leaf of a local ref: the ref and the leaf's number. *)
module Leaf_map = Map.Make (struct
  type t = Core_name.var * int

  let compare (a, leaf) (b, other) =
    match Core_name.compare_var a b with 0 -> Int.compare leaf other | order -> order
end)

(* What an instruction does with a ref that may be local.  Making one in a
   region is Other: it takes some of the region's limit. *)
type access =
  | Makes of { ref : Core_name.var; contents : Core_ir.operand list }
  | Reads of { ref : Core_name.var; leaf : int; into : Core_name.var }
  | Writes of { ref : Core_name.var; leaf : int; value : Core_ir.operand }
  | Other

let access (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> Other
  | Compute computation -> (
      match (computation, instruction.defined) with
      | New_ref { contents; placement = Heap }, [ ref ] -> Makes { ref; contents }
      | Read_ref { ref = Var ref; leaf }, [ into ] -> Reads { ref; leaf; into }
      | Write_ref { ref = Var ref; leaf; value }, [] -> Writes { ref; leaf; value }
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _
          | New_ref { placement = Heap | In _; _ }
          | Read_ref { ref = Var _ | Constant _; _ }
          | Write_ref { ref = Var _ | Constant _; _ }
          | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
          | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          Other)

(* The local refs *)

(* The innermost region open before each instruction of each block. *)
let innermost_regions (func : Ssa_ir.func) (blocks : Ssa_ir.block array) order =
  let entry = Array.make (Array.length blocks) (Option.to_list func.region) in
  let regions = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      let block = blocks.(label) in
      let step open_ (instruction : Ssa_ir.instruction) =
        match (instruction.operation, open_) with
        | Enter_region { region; limit = _ }, _ -> (region :: open_, open_)
        | Leave_region _, _ :: outer -> (outer, open_)
        | Leave_region _, [] -> Internal_error.unlocated "a region is left where none is open"
        | (Compute _ | Load_field _ | Read_flat _ | Write_flat _), _ -> (open_, open_)
      in
      let out, before = List.fold_left_map step entry.(label) block.instructions in
      regions.(label) <- List.map (fun open_ -> List.nth_opt open_ 0) before;
      List.iter (fun target -> entry.(target) <- out) (Liveness.successors block.terminator))
    order;
  regions

(* What [instruction] reads, but for the ref that it reads or writes. *)
let handed_on ~parameters (instruction : Ssa_ir.instruction) =
  match access instruction with
  | Makes { contents = operands; ref = _ } -> operands
  | Reads _ -> []
  | Writes { value; ref = _; leaf = _ } -> [ value ]
  | Other -> Liveness.operands (Place.span instruction.place) ~parameters instruction.operation

(* The refs made in [blocks] that are local, each with the variables that hold
   its leaves' contents where it is made. *)
let local_refs (func : Ssa_ir.func) (blocks : Ssa_ir.block array) order =
  let regions = innermost_regions func blocks order in
  let each f =
    Array.iteri
      (fun label (block : Ssa_ir.block) ->
        List.iter2
          (fun instruction region -> f block instruction region)
          block.instructions regions.(label))
      blocks
  in
  let made = ref Var_map.empty in
  each (fun _ instruction region ->
      match access instruction with
      | Makes { ref; contents } -> made := Var_map.add ref (region, contents) !made
      | Reads _ | Writes _ | Other -> ());
  let keep ref = made := Var_map.remove ref !made in
  let keep_each operands = Var_set.iter keep (Liveness.var_set operands) in
  let passed_by_exits = Liveness.passed_by_exits blocks in
  each (fun block instruction region ->
      keep_each (handed_on ~parameters:block.parameters instruction);
      match access instruction with
      | Reads { ref; into; leaf = _ } -> if Var_set.mem into passed_by_exits then keep ref
      | Writes { ref; leaf = _; value = _ } -> (
          match Var_map.find_opt ref !made with
          | Some (made_in, _) when not (Option.equal Core_name.same_region made_in region) ->
              keep ref
          | Some _ | None -> ())
      | Makes _ | Other -> ());
  Array.iter
    (fun (block : Ssa_ir.block) -> keep_each (Ssa_operands.of_terminator block.terminator))
    blocks;
  Var_map.map snd !made

(* The parameters *)

(* The dominance frontier of each block: the joins that an edge from a block it
   dominates enters and that it does not itself dominate, where a value it
   gives meets others. *)
let frontiers predecessors idom =
  let frontiers = Array.make (Array.length idom) Label_set.empty in
  Array.iteri
    (fun label into ->
      let rec up from =
        if from <> idom.(label) then begin
          frontiers.(from) <- Label_set.add label frontiers.(from);
          up idom.(from)
        end
      in
      match into with [] | [ _ ] -> () | _ :: _ :: _ -> List.iter up into)
    predecessors;
  frontiers

(* What the blocks do with a leaf: those that read it before they give it a
   value, and those that give it one. *)
type uses = { read_first : Label_set.t; given : Label_set.t }

let unused = { read_first = Label_set.empty; given = Label_set.empty }

(* The uses of the leaves of [local], the local refs. *)
let leaf_uses local (blocks : Ssa_ir.block array) =
  let uses = ref Leaf_map.empty in
  let update key change =
    uses :=
      Leaf_map.update key (fun found -> Some (change (Option.value found ~default:unused))) !uses
  in
  let give label key =
    update key (fun uses -> { uses with given = Label_set.add label uses.given })
  in
  let read label key =
    update key (fun uses ->
        if Label_set.mem label uses.given then uses
        else { uses with read_first = Label_set.add label uses.read_first })
  in
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      List.iter
        (fun instruction ->
          match access instruction with
          | Makes { ref; contents } when Var_map.mem ref local ->
              List.iteri (fun leaf _ -> give label (ref, leaf)) contents
          | Reads { ref; leaf; into = _ } when Var_map.mem ref local -> read label (ref, leaf)
          | Writes { ref; leaf; value = _ } when Var_map.mem ref local -> give label (ref, leaf)
          | Makes _ | Reads _ | Writes _ | Other -> ())
        block.instructions)
    blocks;
  !uses

(* The blocks at whose entry a leaf's value is read later. *)
let live_at_entry predecessors { read_first; given } =
  let rec back live = function
    | [] -> live
    | label :: rest when Label_set.mem label live -> back live rest
    | label :: rest ->
        let before =
          List.filter (fun from -> not (Label_set.mem from given)) predecessors.(label)
        in
        back (Label_set.add label live) (List.rev_append before rest)
  in
  back Label_set.empty (Label_set.elements read_first)

(* The blocks that take a leaf as a parameter: where paths that give it a value
   meet, the parameter being a value given there in turn, and it is read
   later. *)
let joins predecessors frontiers uses =
  let live = live_at_entry predecessors uses in
  let rec spread joins = function
    | [] -> joins
    | label :: rest ->
        let added = Label_set.diff (Label_set.inter frontiers.(label) live) joins in
        spread (Label_set.union joins added) (List.rev_append (Label_set.elements added) rest)
  in
  spread Label_set.empty (Label_set.elements uses.given)

(* The function being changed *)

(* [parameters] are the leaves that each block takes, each with its parameter,
   which come before the block's own, so that slot assignment places what a
   loop carries around before what one pass computes; [added] the blocks made
   since, the last first, which follow [blocks]. *)
type cx = {
  local : Core_ir.operand list Var_map.t;
  blocks : Ssa_ir.block array;
  children : int list array;
  parameters : ((Core_name.var * int) * Core_name.var) list array;
  mutable renamed : Core_ir.operand Var_map.t;
  mutable added : Ssa_ir.block list;
}

let resolve cx (operand : Core_ir.operand) =
  match operand with
  | Var var -> Option.value (Var_map.find_opt var cx.renamed) ~default:operand
  | Constant _ -> operand

(* The value of the leaf [key], of [held], the value of each. *)
let value held key =
  match Leaf_map.find_opt key held with
  | Some value -> value
  | None -> Internal_error.unlocated "a ref is read where it was not made"

(* What [held] gives the leaves [target] takes. *)
let passed cx held target = List.map (fun (key, _) -> value held key) cx.parameters.(target)

(* A new block between the one at [place] and [target]: the edge into it
   passes [parameters], and it passes them on with the leaves [target] takes. *)
let between cx held place parameters target =
  let arguments = passed cx held target @ List.map (fun var -> Core_ir.Var var) parameters in
  cx.added <-
    { parameters; instructions = []; terminator = Jump { target; arguments }; place } :: cx.added;
  Array.length cx.blocks + List.length cx.added - 1

(* [terminator], which ends the block at [place] with the leaves [held], giving
   each block it goes to the leaves that block takes: a jump passes them, and
   any other edge goes by a block that does, one for all the edges of the
   terminator into a block that pass nothing. *)
let passing cx names held place (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  let takes target = cx.parameters.(target) <> [] in
  let made = Hashtbl.create 4 in
  let plain target =
    if not (takes target) then target
    else
      match Hashtbl.find_opt made target with
      | Some label -> label
      | None ->
          let label = between cx held place [] target in
          Hashtbl.add made target label;
          label
  in
  let case (case : Ssa_ir.case) : Ssa_ir.case =
    match case with
    | Value_case { value; target } -> Value_case { value; target = plain target }
    | Constructor_case { constructor; fields = []; target } ->
        Constructor_case { constructor; fields = []; target = plain target }
    | Constructor_case { constructor; fields = _ :: _ as fields; target } ->
        if not (takes target) then case
        else
          let fresh parameter =
            Core_name.var names (Core_name.var_name parameter) (Core_name.var_type parameter)
              (Core_name.var_span parameter)
          in
          let own = List.map fresh cx.blocks.(target).parameters in
          Constructor_case { constructor; fields; target = between cx held place own target }
  in
  match terminator with
  | Jump { target; arguments } ->
      Jump { target; arguments = passed cx held target @ arguments }
  | Switch { subject; cases; default } ->
      let cases = List.map case cases in
      Switch { subject; cases; default = Option.map plain default }
  | Compare_branch { comparison; holds; fails } ->
      let holds = plain holds in
      Compare_branch { comparison; holds; fails = plain fails }
  | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      terminator

(* The values of the leaves after [instruction], whose operands are resolved,
   and the instruction if it stays. *)
let step cx held instruction =
  let instruction = Ssa_operands.instruction (resolve cx) instruction in
  match access instruction with
  | Makes { ref; contents } when Var_map.mem ref cx.local ->
      let give (held, leaf) value = (Leaf_map.add (ref, leaf) value held, leaf + 1) in
      (fst (List.fold_left give (held, 0) contents), None)
  | Reads { ref; leaf; into } when Var_map.mem ref cx.local ->
      cx.renamed <- Var_map.add into (value held (ref, leaf)) cx.renamed;
      (held, None)
  | Writes { ref; leaf; value } when Var_map.mem ref cx.local ->
      (Leaf_map.add (ref, leaf) value held, None)
  | Makes _ | Reads _ | Writes _ | Other -> (held, Some instruction)

let rec walk cx names held label =
  let block = cx.blocks.(label) in
  let taken = cx.parameters.(label) in
  let held =
    List.fold_left
      (fun held (key, parameter) -> Leaf_map.add key (Core_ir.Var parameter) held)
      held taken
  in
  let held, instructions = List.fold_left_map (step cx) held block.instructions in
  let terminator =
    passing cx names held block.place (Ssa_operands.terminator (resolve cx) block.terminator)
  in
  cx.blocks.(label) <-
    { block with instructions = List.filter_map Fun.id instructions; terminator };
  List.iter (walk cx names held) cx.children.(label)

(* A parameter for the leaf [leaf] of [ref]. *)
let parameter names (ref, leaf) =
  match Core_name.var_type ref with
  | Ref leaves ->
      Core_name.var names (Core_name.var_name ref) (List.nth leaves leaf) (Core_name.var_span ref)
  | Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner | Writer
  | Function _ ->
      Internal_error.unlocated "a value that is no ref is made as one"

let with_values names (func : Ssa_ir.func) (blocks : Ssa_ir.block array) successors
    { Dominators.order; idom } local =
  let children = Array.make (Array.length blocks) [] in
  let predecessors = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      if label <> 0 then children.(idom.(label)) <- label :: children.(idom.(label));
      List.iter
        (fun target -> predecessors.(target) <- label :: predecessors.(target))
        successors.(label))
    (List.rev order);
  let frontiers = frontiers predecessors idom in
  let parameters = Array.make (Array.length blocks) [] in
  Leaf_map.iter
    (fun key uses ->
      Label_set.iter
        (fun label -> parameters.(label) <- (key, parameter names key) :: parameters.(label))
        (joins predecessors frontiers uses))
    (leaf_uses local blocks);
  let cx = { local; blocks; children; parameters; renamed = Var_map.empty; added = [] } in
  walk cx names Leaf_map.empty 0;
  let taking label (block : Ssa_ir.block) =
    { block with parameters = List.map snd parameters.(label) @ block.parameters }
  in
  {
    func with
    blocks =
      Trivial_parameters.removed
        (List.mapi taking (Array.to_list cx.blocks) @ List.rev cx.added);
  }

let makes_ref (block : Ssa_ir.block) =
  List.exists
    (fun instruction ->
      match access instruction with Makes _ -> true | Reads _ | Writes _ | Other -> false)
    block.instructions

let func names (func : Ssa_ir.func) =
  if not (List.exists makes_ref func.blocks) then func
  else
    let blocks = Array.of_list func.blocks in
    let successors =
      Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks
    in
    let dominators = Dominators.of_successors successors in
    let local = local_refs func blocks dominators.order in
    if Var_map.is_empty local then func
    else with_values names func blocks successors dominators local

let program switch names checked =
  match switch with
  | Keep_refs -> Ok checked
  | Hold_values ->
      let program = Ssa_check.program checked in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func names) program.functions }
