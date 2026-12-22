(* Components: Tarjan's strongly connected components.  [index] is the
   order the walk reached a node in, and [low] the least index of a node
   still on the stack that the node reaches through nodes below it.  A node
   whose [low] is its own index is the first the walk reached of its
   component, which is every node above it on the stack. *)

let unreached = -1

let of_successors successors =
  let count = Array.length successors in
  let index = Array.make count unreached in
  let low = Array.make count 0 in
  let on_stack = Array.make count false in
  let stack = ref [] in
  let reached = ref 0 in
  let found = ref [] in
  let rec popped_to node component =
    match !stack with
    | [] -> invalid_arg "Components: a node reached and not on the stack"
    | top :: rest ->
        stack := rest;
        on_stack.(top) <- false;
        if top = node then top :: component else popped_to node (top :: component)
  in
  let rec visit node =
    index.(node) <- !reached;
    low.(node) <- !reached;
    incr reached;
    stack := node :: !stack;
    on_stack.(node) <- true;
    List.iter
      (fun next ->
        if index.(next) = unreached then begin
          visit next;
          low.(node) <- min low.(node) low.(next)
        end
        else if on_stack.(next) then low.(node) <- min low.(node) index.(next))
      successors.(node);
    if low.(node) = index.(node) then found := popped_to node [] :: !found
  in
  for node = 0 to count - 1 do
    if index.(node) = unreached then visit node
  done;
  List.rev !found
