(* The graph of passes: a node is one parameter of one datatype of the
   declaration, numbered from 0 across the declaration in its order, and
   an edge is a pass, from a parameter of the datatype whose constructor
   holds the use to the parameter of the datatype used that receives it.
   A grown pass lies on a chain back to its parameter exactly when its two
   nodes are in one strongly connected component. *)

type growth = {
  constructor : Constructor.t;
  parameters : Types.t list;
  use : Types.t;
  parameter : Types.t;
}

type pass = { source : int; target : int; grown : growth option }

module Int_set = Set.Make (Int)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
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

(* The passes of the uses in [constructor]'s argument, last first, before
   [passes].  The parameters of its datatype, which its scheme
   quantifies, are the nodes from that datatype's first one. *)
let constructor_passes first_nodes passes
    ((constructor : Constructor.t), (scheme : Types.scheme)) =
  let parameters = Types.quantified_types scheme in
  let first =
    match Tycon_map.find_opt constructor.tycon first_nodes with
    | Some first -> first
    | None -> Internal_error.unlocated "a constructor of another declaration"
  in
  let node_of variable =
    let rec position index = function
      | [] ->
          Internal_error.unlocated
            "a type variable that is not a parameter of its datatype"
      | parameter :: rest -> (
          match Types.view parameter with
          | Variable other when Types.same_variable variable other ->
              first + index
          | Variable _ | Constructed _ | Function _ | Tuple _ | Record _ ->
              position (index + 1) rest)
    in
    position 0 parameters
  in
  let passes = ref passes in
  let pass_on use target argument held =
    match Types.view argument with
    | Variable variable ->
        passes := { source = node_of variable; target; grown = None } :: !passes
    | Constructed _ | Function _ | Tuple _ | Record _ ->
        Int_set.iter
          (fun source ->
            let parameter =
              match List.nth_opt parameters (source - first) with
              | Some parameter -> parameter
              | None -> Internal_error.unlocated "a node of another datatype"
            in
            let growth = { constructor; parameters; use; parameter } in
            passes := { source; target; grown = Some growth } :: !passes)
          held
  in
  (* The nodes [ty] holds, each use in it passing its arguments on: one
     walk of the argument, each part's nodes computed once. *)
  let rec holds ty =
    match Types.view ty with
    | Variable variable -> Int_set.singleton (node_of variable)
    | Tuple components -> union (List.map holds components)
    | Record fields ->
        union (List.map (fun (field : Types.field) -> holds field.field_ty) fields)
    | Function { domain; range } -> Int_set.union (holds domain) (holds range)
    | Constructed { tycon; args } ->
        let held = List.map holds args in
        (match Tycon_map.find_opt tycon first_nodes with
        | Some target_first ->
            List.iteri
              (fun index (argument, held) ->
                pass_on ty (target_first + index) argument held)
              (List.combine args held)
        | None -> ());
        union held
  in
  (match (constructor.has_argument, Types.view scheme.body) with
  | false, _ -> ()
  | true, Function { domain; _ } -> ignore (holds domain)
  | true, (Variable _ | Constructed _ | Tuple _ | Record _) ->
      Internal_error.unlocated
        "a constructor with an argument and no function type");
  !passes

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

let growth datatypes =
  let first_nodes, count = numbered datatypes in
  let passes =
    List.rev
      (List.fold_left
         (fun passes (declaration : Typed_tree.datatype_declaration) ->
           List.fold_left
             (constructor_passes first_nodes)
             passes declaration.constructors)
         [] datatypes)
  in
  let component = components count passes in
  List.find_map
    (fun { source; target; grown } ->
      match grown with
      | Some growth when component.(source) = component.(target) ->
          Some growth
      | Some _ | None -> None)
    passes
