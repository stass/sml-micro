(* The graph of passes: a node is one parameter of one datatype of the
   declaration, numbered from 0 across the declaration in its order, and
   an edge is a pass, from a parameter of the datatype whose constructor
   holds the use to the parameter of the datatype used that receives it.
   A grown pass lies on a chain back to its parameter exactly when its two
   nodes are in one strongly connected component.

   A constructor's argument is a graph of shared parts, not a tree: an
   abbreviation's expansion holds its argument at every place its body
   names the parameter, so [int p p ... p], with [type 'a p = 'a * 'a],
   is a tree of 2^n nodes made of n + 1 parts, and a closed
   abbreviation's body is one part wherever it is used.  The parameters a
   part holds and the passes it adds depend only on that part: a part
   that holds a parameter belongs to the constructors of that parameter's
   datatype, and a part that holds none adds no passes.  So the walk
   visits each part once for the whole declaration, by physical identity,
   and the first constructor to meet a part is the one its passes name.

   Bounds.  The walk spends the typing budget (Types.charge): a step for
   each visit, for each comparison of a part with another its table holds
   in the same bucket, for each comparison of a variable with its
   datatype's parameters, and for each parameter the parts of a new part
   hold (which bounds the union of their sets and the passes a use adds).
   Past the budget, or deeper than [Types.max_depth] (the walk recurses on
   the native stack), the check stops at that bound.  Tarjan's algorithm
   keeps its path on the heap, so a long chain of passes costs no native
   stack. *)

type growth = {
  constructor : Constructor.t;
  use : Types.t;
  parameter : Types.t;
}

type verdict = { growth : growth option; steps : int }

type pass = { source : int; target : int; grown : growth option }

module Int_set = Set.Make (Int)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
end)

(* The typing budget, and the steps the check has spent of it. *)
type budget = { cx : Types.cx; mutable spent : int }

exception Stopped of Types.bound

let spend budget steps =
  match Types.charge budget.cx steps with
  | Within () -> budget.spent <- budget.spent + steps
  | Beyond bound -> raise (Stopped bound)

(* The parts the walk has met, by physical identity, each with the nodes
   it holds.  [Hashtbl.hash] reads only the top of a part, so parts of one
   shape share a bucket; each comparison there is a step. *)
type parts = {
  find : Types.t -> Int_set.t option;
  add : Types.t -> Int_set.t -> unit;
}

let parts budget =
  let module Table = Hashtbl.Make (struct
    type t = Types.t

    let equal a b =
      spend budget 1;
      a == b

    let hash = Hashtbl.hash
  end) in
  let table = Table.create 64 in
  { find = Table.find_opt table; add = Table.add table }

(* The nodes the parts of a new part hold together, a step for each. *)
let union budget sets =
  List.fold_left
    (fun union set ->
      spend budget (Int_set.cardinal set);
      Int_set.union union set)
    Int_set.empty sets

(* The first node of each datatype of the declaration, by its type
   constructor, and the count of nodes. *)
let numbered (datatypes : Typed_tree.datatype_declaration list) =
  List.fold_left
    (fun (first_nodes, count) (declaration : Typed_tree.datatype_declaration) ->
      let tycon = Types.Datatype declaration.datatype in
      (Tycon_map.add tycon count first_nodes, count + Types.arity tycon))
    (Tycon_map.empty, 0) datatypes

(* The parameters of one datatype of the declaration: its nodes are those
   from [first], one for each of [parameters] and its variable. *)
type datatype = {
  first : int;
  parameters : Types.t array;
  variables : Types.variable array;
}

(* The parameters of [declaration]'s datatype, made once for all its
   constructors (a step each): each constructor's scheme quantifies the
   same ones (Infer). *)
let datatype budget first_nodes (declaration : Typed_tree.datatype_declaration)
    (scheme : Types.scheme) =
  let first =
    match Tycon_map.find_opt (Datatype declaration.datatype) first_nodes with
    | Some first -> first
    | None -> Internal_error.unlocated "a datatype of another declaration"
  in
  let parameters = Array.of_list (Types.quantified_types scheme) in
  spend budget (Array.length parameters);
  let variables =
    Array.map
      (fun parameter ->
        match Types.view parameter with
        | Variable variable -> variable
        | Constructed _ | Function _ | Tuple _ | Record _ ->
            Internal_error.unlocated "a datatype parameter that is a type")
      parameters
  in
  { first; parameters; variables }

(* [passes] with those of the uses in [constructor]'s argument not met
   before, last first; [constructor] is of the datatype [own]. *)
let constructor_passes budget first_nodes seen own passes
    ((constructor : Constructor.t), (scheme : Types.scheme)) =
  let { first; parameters; variables } = own in
  let node_of variable =
    let rec find index =
      if index = Array.length variables then
        Internal_error.unlocated
          "a type variable that is not a parameter of its datatype"
      else (
        spend budget 1;
        if Types.same_variable variable variables.(index) then first + index
        else find (index + 1))
    in
    find 0
  in
  (* Every node a part met from [constructor] holds is a parameter of its
     datatype (header), so one of [parameters]. *)
  let parameter_of node = parameters.(node - first) in
  (* [passes] with those [use] adds for [argument], which holds [held] and
     goes to [target]: unchanged from the parameter it is, or grown from
     each it holds. *)
  let pass_on ~use ~argument target held passes =
    match Types.view argument with
    | Variable _ ->
        (* [held] is the one node of the parameter [argument] is. *)
        { source = Int_set.min_elt held; target; grown = None } :: passes
    | Constructed _ | Function _ | Tuple _ | Record _ ->
        Int_set.fold
          (fun source passes ->
            let growth =
              { constructor; use; parameter = parameter_of source }
            in
            { source; target; grown = Some growth } :: passes)
          held passes
  in
  (* [passes] with those of each use in [ty] not met before, left to
     right, and the nodes [ty] holds. *)
  let rec holds depth passes ty =
    if depth > Types.max_depth then raise (Stopped Too_deep);
    spend budget 1;
    match seen.find ty with
    | Some held -> (passes, held)
    | None ->
        let passes, held = holds_unseen depth passes ty in
        seen.add ty held;
        (passes, held)
  and holds_unseen depth passes ty =
    match Types.view ty with
    | Variable variable -> (passes, Int_set.singleton (node_of variable))
    | Tuple components -> holds_all depth passes components
    | Record fields ->
        holds_all depth passes
          (List.map (fun (field : Types.field) -> field.field_ty) fields)
    | Function { domain; range } -> holds_all depth passes [ domain; range ]
    | Constructed { tycon; args } ->
        let target_first = Tycon_map.find_opt tycon first_nodes in
        let pass_argument (index, passes) argument =
          let passes, held = holds (depth + 1) passes argument in
          let passes =
            match target_first with
            | None -> passes
            | Some target_first ->
                pass_on ~use:ty ~argument (target_first + index) held passes
          in
          ((index + 1, passes), held)
        in
        let (_, passes), held =
          List.fold_left_map pass_argument (0, passes) args
        in
        (passes, union budget held)
  and holds_all depth passes types =
    let passes, held = List.fold_left_map (holds (depth + 1)) passes types in
    (passes, union budget held)
  in
  match (constructor.has_argument, Types.view scheme.body) with
  | false, _ -> passes
  | true, Function { domain; _ } -> fst (holds 0 passes domain)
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
  (* [node] numbered and on the stack, with its successors to follow. *)
  let start node =
    index.(node) <- !visited;
    low.(node) <- !visited;
    incr visited;
    stack := node :: !stack;
    on_stack.(node) <- true;
    (node, successors.(node))
  in
  let finish node =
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
  (* The recursion of the algorithm, with its path of nodes (innermost
     first, each with the successors it has still to follow) on the heap. *)
  let rec follow = function
    | [] -> ()
    | (node, next :: rest) :: path ->
        if index.(next) < 0 then follow (start next :: (node, rest) :: path)
        else (
          if on_stack.(next) then low.(node) <- Int.min low.(node) index.(next);
          follow ((node, rest) :: path))
    | (node, []) :: path ->
        finish node;
        (match path with
        | (parent, _) :: _ -> low.(parent) <- Int.min low.(parent) low.(node)
        | [] -> ());
        follow path
  in
  for node = 0 to count - 1 do
    if index.(node) < 0 then follow [ start node ]
  done;
  component


let check cx datatypes =
  let budget = { cx; spent = 0 } in
  let first_nodes, count = numbered datatypes in
  let seen = parts budget in
  let declaration_passes passes
      (declaration : Typed_tree.datatype_declaration) =
    match declaration.constructors with
    | [] -> passes
    | (_, scheme) :: _ ->
        let own = datatype budget first_nodes declaration scheme in
        List.fold_left
          (constructor_passes budget first_nodes seen own)
          passes declaration.constructors
  in
  match List.fold_left declaration_passes [] datatypes with
  | exception Stopped bound -> Types.Beyond bound
  | passes ->
      let passes = List.rev passes in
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
      Within { growth; steps = budget.spent }
