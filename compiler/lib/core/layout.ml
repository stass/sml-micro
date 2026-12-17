(* Layout: the words of every leaf type (design 6, "Representation of
   datatypes"; normative form spec/layout, whose steps the comments
   name).

   Data flow.  [program] first finds the instances that step 1 boxes,
   from the declarations alone ([recursive]): the instances, other than
   those of [option], in a strongly connected component of the graph of
   payloads that has a cycle.  Then it represents each instance on
   demand ([representation_of]), expanding the payload of each
   constructor into words and representing a payload instance first.

   Invariants.  Once step 1's instances are taken out, the graph of
   payloads has no cycle, since every cycle holds a declared datatype,
   which step 1 boxes; so representing on demand ends, whatever order
   the declarations come in.  Every instance has exactly one
   representation, and the words of a datatype as a component are the
   words it occupies in a frame: so a flat instance nested in a payload
   contributes its tag and payload words in order (step 2). *)

type word = Scalar | Reference | Nullable_reference

type representation =
  | Enumeration
  | Nullable
  | Flat of { tagged : bool; payload : word list }
  | Boxed

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

module Datatype_set = Set.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

type t = representation Datatype_map.t

(* spec/layout's bound flat_payload_slots: "no payload needs more than
   three slots" (step 3). *)
let max_flat_payload = 3

let representation_words = function
  | Enumeration -> [ Scalar ]
  | Nullable -> [ Nullable_reference ]
  | Boxed -> [ Reference ]
  | Flat { tagged = true; payload } -> Scalar :: payload
  | Flat { tagged = false; payload } -> payload

let leaf_words representation_of (leaf : Core_type.leaf) =
  match leaf with
  | Integer (I64 | U64) -> [ Scalar; Scalar ]
  | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Bool | Char -> [ Scalar ]
  | Datatype datatype -> representation_words (representation_of datatype)

(* Step 1 *)

let payload_instances (declaration : Core_ir.datatype_declaration) =
  List.concat_map
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.filter_map
        (fun (leaf : Core_type.leaf) ->
          match leaf with
          | Datatype datatype -> Some datatype
          | Integer _ | Bool | Char -> None)
        constructor.payload_types)
    declaration.constructors

(* Tarjan's strongly connected components over the payload graph, one
   visit of each instance and edge.  [index] and [low] are the visit
   numbers and lowest reachable ones; [stack] holds the instances whose
   component is not closed yet. *)
type search = {
  successors : Core_type.datatype -> Core_type.datatype list;
  mutable visits : int;
  mutable index : int Datatype_map.t;
  mutable low : int Datatype_map.t;
  mutable stack : Core_type.datatype list;
  mutable on_stack : Datatype_set.t;
  mutable components : Core_type.datatype list list;
}

(* A tree edge lowers [low] to the child's [low]; an edge to an instance
   still on the stack, to that instance's [index]; an edge to a closed
   component, nothing.  Recursion is as deep as the longest chain of
   payloads, at most the instances Mono caps. *)
let rec connect search datatype =
  let number = search.visits in
  search.visits <- number + 1;
  search.index <- Datatype_map.add datatype number search.index;
  search.low <- Datatype_map.add datatype number search.low;
  search.stack <- datatype :: search.stack;
  search.on_stack <- Datatype_set.add datatype search.on_stack;
  let lower_to bound =
    let low = Datatype_map.find datatype search.low in
    search.low <- Datatype_map.add datatype (Int.min low bound) search.low
  in
  List.iter
    (fun next ->
      match Datatype_map.find_opt next search.index with
      | None ->
          connect search next;
          lower_to (Datatype_map.find next search.low)
      | Some index when Datatype_set.mem next search.on_stack -> lower_to index
      | Some _ -> ())
    (search.successors datatype);
  if Datatype_map.find datatype search.low = number then begin
    let rec close component = function
      | top :: rest ->
          search.on_stack <- Datatype_set.remove top search.on_stack;
          if Core_type.same_datatype top datatype then (top :: component, rest)
          else close (top :: component) rest
      | [] -> Internal_error.unlocated "a component with no root on the stack"
    in
    let component, rest = close [] search.stack in
    search.stack <- rest;
    search.components <- component :: search.components
  end

(* The instances, other than those of [option], on a cycle through
   constructor payloads: in a component of two or more, or naming
   themselves. *)
let recursive (declared : Core_ir.datatype_declaration Datatype_map.t) =
  let successors datatype =
    match Datatype_map.find_opt datatype declared with
    | Some declaration -> payload_instances declaration
    | None ->
        Internal_error.at
          (Core_type.datatype_span datatype)
          "a payload names a datatype instance with no declaration"
  in
  let search =
    {
      successors;
      visits = 0;
      index = Datatype_map.empty;
      low = Datatype_map.empty;
      stack = [];
      on_stack = Datatype_set.empty;
      components = [];
    }
  in
  Datatype_map.iter
    (fun datatype _ ->
      if not (Datatype_map.mem datatype search.index) then
        connect search datatype)
    declared;
  let cyclic = function
    | [ datatype ] ->
        List.exists (Core_type.same_datatype datatype) (successors datatype)
    | _ :: _ :: _ -> true
    | [] -> Internal_error.unlocated "an empty component"
  in
  let is_option datatype = (Datatype_map.find datatype declared).option in
  List.fold_left
    (fun boxed component ->
      match List.filter (fun member -> not (is_option member)) component with
      | _ when not (cyclic component) -> boxed
      | [] ->
          (* A finite type expression cannot make a cycle of options. *)
          Internal_error.unlocated "a cycle of option instances alone"
      | declared_datatypes ->
          List.fold_left (Fun.flip Datatype_set.add) boxed declared_datatypes)
    Datatype_set.empty search.components

(* Steps 2 to 6 *)

(* Under a tag every reference word is nullable (step 4), and step 3
   compares the payloads in that form. *)
let weak =
  List.map (function
    | Reference -> Nullable_reference
    | (Scalar | Nullable_reference) as word -> word)

let equal_word a b =
  match (a, b) with
  | Scalar, Scalar
  | Reference, Reference
  | Nullable_reference, Nullable_reference ->
      true
  | (Scalar | Reference | Nullable_reference), _ -> false

(* Two payloads agree when every position both use holds the same kind:
   one is a prefix of the other. *)
let rec agree a b =
  match (a, b) with
  | [], _ | _, [] -> true
  | x :: a, y :: b -> equal_word x y && agree a b

let fits payload = List.length payload <= max_flat_payload

let nullary payload = List.is_empty payload

(* Step 5's reference: the payload of an [option]'s [SOME] that is one
   non-nullable reference. *)
let one_reference = function
  | [ Reference ] -> true
  | [] | (Scalar | Reference | Nullable_reference) :: _ -> false

(* [payloads]: the expanded payload of each constructor of an instance
   step 1 did not box, in declaration order (step 2). *)
let represent span ~option payloads =
  match payloads with
  | [] -> Internal_error.at span "a datatype instance with no constructor"
  | [ payload ] ->
      if fits payload then Flat { tagged = false; payload } else Boxed
  | _ :: _ :: _ when List.for_all nullary payloads -> Enumeration
  | _ :: _ :: _ when option && List.exists one_reference payloads -> Nullable
  | _ :: _ :: _ ->
      let payloads = List.map weak payloads in
      let widest =
        List.fold_left
          (fun widest payload ->
            if List.length payload > List.length widest then payload
            else widest)
          [] payloads
      in
      if fits widest && List.for_all (agree widest) payloads then
        Flat { tagged = true; payload = widest }
      else Boxed

let program declarations =
  let declared =
    List.fold_left
      (fun declared (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared declaration declared)
      Datatype_map.empty declarations
  in
  let boxed = recursive declared in
  let laid_out = ref Datatype_map.empty in
  let rec representation_of datatype =
    match Datatype_map.find_opt datatype !laid_out with
    | Some representation -> representation
    | None ->
        let representation =
          if Datatype_set.mem datatype boxed then Boxed
          else
            let declaration = Datatype_map.find datatype declared in
            represent
              (Core_type.datatype_span datatype)
              ~option:declaration.option
              (List.map
                 (fun (constructor : Core_ir.constructor_declaration) ->
                   List.concat_map
                     (leaf_words representation_of)
                     constructor.payload_types)
                 declaration.constructors)
        in
        laid_out := Datatype_map.add datatype representation !laid_out;
        representation
  in
  Datatype_map.iter
    (fun datatype _ -> ignore (representation_of datatype))
    declared;
  !laid_out

let representation t datatype =
  match Datatype_map.find_opt datatype t with
  | Some representation -> representation
  | None ->
      Internal_error.at
        (Core_type.datatype_span datatype)
        "a datatype instance layout was not given"

let words t leaf = leaf_words (representation t) leaf

let count t leaves =
  List.fold_left (fun sum leaf -> sum + List.length (words t leaf)) 0 leaves
