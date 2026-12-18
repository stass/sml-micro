(* The graph of passes: a node is one parameter of one datatype of the
   declaration, numbered from 0 across the declaration in its order, and
   an edge is a pass, from a parameter of the datatype whose constructor
   holds the use to the parameter of the datatype used that receives it.
   A grown pass lies on a chain back to its parameter exactly when its two
   nodes are in one strongly connected component.

   A constructor's argument is a graph of shared parts, not a tree: an
   abbreviation's expansion holds its argument at every place its body
   names the parameter, so [int p p ... p], with [type 'a p = 'a * 'a],
   is a tree of 2^n nodes made of n + 1 parts.  The parameters a part
   holds and the passes it adds depend only on that part, so the walk
   visits each part once, by physical identity, and stays linear. *)

type growth = {
  constructor : Constructor.t;
  use : Types.t;
  parameter : Types.t;
}

type verdict = { growth : growth option; visited : int }

type pass = { source : int; target : int; grown : growth option }

(* What the walk has found so far: the passes, last first, and the parts
   it has visited, once more for each time a part is met again. *)
type walk = { passes : pass list; visits : int }

module Int_set = Set.Make (Int)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
end)

(* A part of a type, by physical identity. *)
module Parts = Hashtbl.Make (struct
  type t = Types.t

  let equal = ( == )
  let hash = Hashtbl.hash
end)

let union sets = List.fold_left Int_set.union Int_set.empty sets

(* The first node of each datatype of the declaration, by its type
   constructor, and the count of nodes. *)
let numbered (datatypes : Typed_tree.datatype_declaration list) =
  List.fold_left
    (fun (first_nodes, count) (declaration : Typed_tree.datatype_declaration) ->
      let tycon = Types.Datatype declaration.datatype in
      (Tycon_map.add tycon count first_nodes, count + Types.arity tycon))
    (Tycon_map.empty, 0) datatypes

(* [walk] with the passes of the uses in [constructor]'s argument.  The
   parameters of its datatype, which its scheme quantifies, are the nodes
   from that datatype's first one. *)
let constructor_passes first_nodes walk
    ((constructor : Constructor.t), (scheme : Types.scheme)) =
  let first =
    match Tycon_map.find_opt constructor.tycon first_nodes with
    | Some first -> first
    | None -> Internal_error.unlocated "a constructor of another declaration"
  in
  let nodes =
    List.mapi
      (fun index parameter -> (first + index, parameter))
      (Types.quantified_types scheme)
  in
  let node_of variable =
    let is_variable (node, parameter) =
      match Types.view parameter with
      | Variable other when Types.same_variable variable other -> Some node
      | Variable _ | Constructed _ | Function _ | Tuple _ | Record _ -> None
    in
    match List.find_map is_variable nodes with
    | Some node -> node
    | None ->
        Internal_error.unlocated
          "a type variable that is not a parameter of its datatype"
  in
  let parameter_of node =
    match List.assoc_opt node nodes with
    | Some parameter -> parameter
    | None -> Internal_error.unlocated "a node of another datatype"
  in
  (* [passes] with those of [argument], which [use] passes to [target]:
     unchanged from the parameter it is, or grown from each it holds. *)
  let pass_on use target argument held passes =
    match Types.view argument with
    | Variable variable ->
        { source = node_of variable; target; grown = None } :: passes
    | Constructed _ | Function _ | Tuple _ | Record _ ->
        Int_set.fold
          (fun source passes ->
            let parameter = parameter_of source in
            let growth = { constructor; use; parameter } in
            { source; target; grown = Some growth } :: passes)
          held passes
  in
  let seen = Parts.create 16 in
  (* [walk] with the passes of each use in [ty] not visited before, left
     to right, and the nodes [ty] holds. *)
  let rec holds walk ty =
    let walk = { walk with visits = walk.visits + 1 } in
    match Parts.find_opt seen ty with
    | Some held -> (walk, held)
    | None ->
        let walk, held = holds_unseen walk ty in
        Parts.add seen ty held;
        (walk, held)
  and holds_unseen walk ty =
    match Types.view ty with
    | Variable variable -> (walk, Int_set.singleton (node_of variable))
    | Tuple components -> holds_all walk components
    | Record fields ->
        holds_all walk
          (List.map (fun (field : Types.field) -> field.field_ty) fields)
    | Function { domain; range } -> holds_all walk [ domain; range ]
    | Constructed { tycon; args } ->
        let target_first = Tycon_map.find_opt tycon first_nodes in
        let argument (index, walk) argument =
          let walk, held = holds walk argument in
          let passes =
            match target_first with
            | None -> walk.passes
            | Some target_first ->
                pass_on ty (target_first + index) argument held walk.passes
          in
          ((index + 1, { walk with passes }), held)
        in
        let (_, walk), held = List.fold_left_map argument (0, walk) args in
        (walk, union held)
  and holds_all walk types =
    let walk, held = List.fold_left_map holds walk types in
    (walk, union held)
  in
  match (constructor.has_argument, Types.view scheme.body) with
  | false, _ -> walk
  | true, Function { domain; _ } -> fst (holds walk domain)
  | true, (Variable _ | Constructed _ | Tuple _ | Record _) ->
      Internal_error.unlocated
        "a constructor with an argument and no function type"

(* Tarjan's algorithm: the strongly connected component of each node. *)
let components count (passes : pass list) =
  let successors = Array.make count [] in
  List.iter
    (fun { source; target; _ } ->
      successors.(source) <- target :: successors.(source))
    passes;
  let index = Array.make count (-1) in
  let low = Array.make count 0 in
  let on_stack = Array.make count false in
  let component = Array.make count (-1) in
  let visited = ref 0 in
  let found = ref 0 in
  let stack = ref [] in
  let rec visit node =
    index.(node) <- !visited;
    low.(node) <- !visited;
    incr visited;
    stack := node :: !stack;
    on_stack.(node) <- true;
    List.iter
      (fun next ->
        if index.(next) < 0 then (
          visit next;
          low.(node) <- Int.min low.(node) low.(next))
        else if on_stack.(next) then
          low.(node) <- Int.min low.(node) index.(next))
      successors.(node);
    if low.(node) = index.(node) then (
      let rec pop () =
        match !stack with
        | [] -> Internal_error.unlocated "a component's root left the stack"
        | top :: rest ->
            stack := rest;
            on_stack.(top) <- false;
            component.(top) <- !found;
            if top <> node then pop ()
      in
      pop ();
      incr found)
  in
  for node = 0 to count - 1 do
    if index.(node) < 0 then visit node
  done;
  component

let check datatypes =
  let first_nodes, count = numbered datatypes in
  let walk =
    List.fold_left
      (fun walk (declaration : Typed_tree.datatype_declaration) ->
        List.fold_left
          (constructor_passes first_nodes)
          walk declaration.constructors)
      { passes = []; visits = 0 } datatypes
  in
  let passes = List.rev walk.passes in
  let component = components count passes in
  let growth =
    List.find_map
      (fun { source; target; grown } ->
        match grown with
        | Some growth when component.(source) = component.(target) ->
            Some growth
        | Some _ | None -> None)
      passes
  in
  { growth; visited = walk.visits }
