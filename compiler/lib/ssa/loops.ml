(* Loops: the natural loops of a function's blocks, from the dominators. *)

type loop = { header : Ssa_ir.label; holds : bool array; each_pass : bool array }

let of_blocks (blocks : Ssa_ir.block array) =
  let successors =
    Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks
  in
  let predecessors = Array.make (Array.length blocks) [] in
  Array.iteri
    (fun from ->
      List.iter (fun target -> predecessors.(target) <- from :: predecessors.(target)))
    successors;
  let { Dominators.idom; _ } = Dominators.of_successors successors in
  let rec dominates above block =
    block = above || (idom.(block) >= 0 && idom.(block) <> block && dominates above idom.(block))
  in
  let loop header =
    match List.filter (dominates header) predecessors.(header) with
    | [] -> None
    | jumps_back ->
        let holds = Array.make (Array.length blocks) false in
        holds.(header) <- true;
        let rec enter block =
          if not holds.(block) then begin
            holds.(block) <- true;
            List.iter enter predecessors.(block)
          end
        in
        List.iter enter jumps_back;
        let each_pass =
          Array.mapi (fun block held -> held && List.for_all (dominates block) jumps_back) holds
        in
        Some { header; holds; each_pass }
  in
  List.filter_map loop (List.init (Array.length blocks) Fun.id)
