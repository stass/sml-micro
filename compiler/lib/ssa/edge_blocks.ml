(* Edge_blocks: a block for work that one edge alone needs (see the
   interface). *)

(* [terminator] with [edge] of each block it goes to in that block's place,
   but for those it passes a payload or a region's leaves. *)
let retarget edge (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Jump { target; arguments } -> Jump { target = edge target; arguments }
  | Switch { subject; cases; default } ->
      let case (case : Ssa_ir.case) : Ssa_ir.case =
        match case with
        | Constructor_case { constructor; fields = []; target } ->
            Constructor_case { constructor; fields = []; target = edge target }
        | Constructor_case { fields = _ :: _; _ } -> case
        | Value_case { value; target } -> Value_case { value; target = edge target }
      in
      Switch { subject; cases = List.map case cases; default = Option.map edge default }
  | Compare_branch { comparison; holds; fails } ->
      Compare_branch { comparison; holds = edge holds; fails = edge fails }
  | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      terminator

(* The edges of [blocks]: the blocks each goes to, and those that go to it,
   one for each edge, so that a block two cases of one switch share has two. *)
let edges (blocks : Ssa_ir.block array) =
  let successors =
    Array.map
      (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator)
      blocks
  in
  let predecessors = Array.make (Array.length blocks) [] in
  Array.iteri
    (fun label targets ->
      List.iter (fun target -> predecessors.(target) <- label :: predecessors.(target)) targets)
    successors;
  (successors, predecessors)

(* [blocks] and after them an empty one on each edge that passes nothing from
   a block with several ways to go to a block that others enter: work that
   path alone needs has a place there. *)
let with_edge_blocks (blocks : Ssa_ir.block array) =
  let successors, predecessors = edges blocks in
  let count = Array.length blocks in
  let made = ref [] in
  let split label (block : Ssa_ir.block) =
    let on_edge target =
      if target <> 0 && List.compare_length_with predecessors.(target) 1 <= 0 then target
      else begin
        let edge : Ssa_ir.block =
          {
            parameters = [];
            instructions = [];
            terminator = Jump { target; arguments = [] };
            place = block.place;
          }
        in
        made := edge :: !made;
        count + List.length !made - 1
      end
    in
    match successors.(label) with
    | [] | [ _ ] -> block
    | _ :: _ :: _ -> { block with terminator = retarget on_edge block.terminator }
  in
  let blocks = Array.mapi split blocks in
  Array.append blocks (Array.of_list (List.rev !made))

(* [blocks] without those past the first [count] that nothing was put in. *)
let without_empty_edges count (blocks : Ssa_ir.block array) =
  let past label =
    let block = blocks.(label) in
    match (block.instructions, block.terminator) with
    | [], Jump { target; arguments = [] } when label >= count -> Some target
    | ( _,
        ( Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ) ) ->
        None
  in
  let labels = Array.make (Array.length blocks) 0 in
  let kept = ref 0 in
  Array.iteri
    (fun label _ ->
      labels.(label) <- !kept;
      if Option.is_none (past label) then incr kept)
    blocks;
  let written label = labels.(Option.value (past label) ~default:label) in
  List.filteri (fun label _ -> Option.is_none (past label)) (Array.to_list blocks)
  |> List.map (fun (block : Ssa_ir.block) ->
      { block with terminator = retarget written block.terminator })
