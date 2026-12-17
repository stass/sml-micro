(* Dominators by the iteration of Cooper, Harvey and Kennedy ("A Simple,
   Fast Dominance Algorithm"): a depth-first walk from the root gives the
   reverse postorder, then each pass sets a node's immediate dominator to
   the meeting point of its processed predecessors' dominators, walking up
   from the later of two nodes in that order, until a pass changes
   nothing. *)

type t = { order : int list; idom : int array }

let reverse_postorder successors =
  let seen = Array.make (Array.length successors) false in
  let order = ref [] in
  let rec visit node =
    if not seen.(node) then begin
      seen.(node) <- true;
      List.iter visit successors.(node);
      order := node :: !order
    end
  in
  if Array.length successors > 0 then visit 0;
  !order

let of_successors successors =
  let count = Array.length successors in
  let order = reverse_postorder successors in
  let position = Array.make count 0 in
  List.iteri (fun index node -> position.(node) <- index) order;
  let predecessors = Array.make count [] in
  Array.iteri
    (fun node targets ->
      List.iter (fun target -> predecessors.(target) <- node :: predecessors.(target)) targets)
    successors;
  let idom = Array.make count (-1) in
  if count > 0 then idom.(0) <- 0;
  let rec intersect a b =
    if a = b then a
    else if position.(a) > position.(b) then intersect idom.(a) b
    else intersect a idom.(b)
  in
  let changed = ref true in
  while !changed do
    changed := false;
    List.iter
      (fun node ->
        if node <> 0 then
          match List.filter (fun p -> idom.(p) >= 0) predecessors.(node) with
          | [] -> ()
          | first :: rest ->
              let found = List.fold_left intersect first rest in
              if idom.(node) <> found then begin
                idom.(node) <- found;
                changed := true
              end)
      order
  done;
  { order; idom }
