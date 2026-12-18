(* Layout: the words of every leaf type (design 6, "Representation of
   datatypes"; normative form spec/layout, whose steps the comments
   name).

   Data flow.  [program] first finds the instances that step 1 boxes,
   from the declarations alone ([recursive]): the instances of
   declarations that are not exempt in a strongly connected component of
   the graph of payloads that has a cycle.  Then it represents each
   instance on demand ([representation_of]), expanding the payload of
   each constructor into words and representing a payload instance first;
   a boxed instance's null constructor is found by occupancy
   ([occupies]), without expanding its payloads.  Once every instance is
   represented, a boxed constructor's object is its expansion
   ([object_words]), and [program] refuses the first whose object exceeds
   the limit of a shape with a reference bitmap ([oversized]).

   Invariants.  Once step 1's instances are taken out, the graph of
   payloads has no cycle, since every cycle holds an instance of a
   declaration that is not exempt, which step 1 boxes; so representing on
   demand and deciding occupancy end, whatever order the declarations
   come in.  Every instance has exactly one representation, and the
   words of a datatype as a component are the words it occupies in a
   frame: so a flat instance nested in a payload contributes its tag and
   payload words in order (step 2).  Null is a datatype's own first
   nullary constructor, and only a [Nullable] or [Boxed] representation
   names one. *)

type word = Scalar | Reference | Nullable_reference

type representation =
  | Enumeration
  | Nullable of { null : int }
  | Flat of { tagged : bool; payload : word list }
  | Boxed of { null : int option; constructor_count : int }

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

module Datatype_set = Set.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

type t = {
  representations : representation Datatype_map.t;
  constructors : Core_ir.constructor_declaration array Datatype_map.t;
      (* each instance's constructors by number, read in constant time *)
  declarations : Core_ir.datatype_declaration list;
}

type too_large = {
  datatype : Core_type.datatype;
  constructor : string;
  words : int;
}

(* spec/layout's bound flat_payload_slots: "no payload needs more than
   three slots" (step 3). *)
let max_flat_payload = 3

(* spec/layout's bound object_payload_words (Object layout, Limits). *)
let max_object_payload_words = 256

let representation_words = function
  | Enumeration -> [ Scalar ]
  | Nullable _ | Boxed { null = Some _; _ } -> [ Nullable_reference ]
  | Boxed { null = None; _ } -> [ Reference ]
  | Flat { tagged = true; payload } -> Scalar :: payload
  | Flat { tagged = false; payload } -> payload

let leaf_words representation_of (leaf : Core_type.leaf) =
  match leaf with
  | Integer (I64 | U64) | Float F64 -> [ Scalar; Scalar ]
  | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Float F32 | Bool | Char -> [ Scalar ]
  | Datatype datatype -> representation_words (representation_of datatype)
  | Ref _ | Array _ | Vector _ -> [ Reference ]

(* Step 1 *)

let payload_instances (declaration : Core_ir.datatype_declaration) =
  List.concat_map
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.filter_map
        (fun (leaf : Core_type.leaf) ->
          match leaf with
          | Datatype datatype -> Some datatype
          (* An object holds its leaves in an object of its own, so step 1
             does not look through it. *)
          | Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ ->
              None)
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

(* Step 1: the instances of declarations that are not exempt on a cycle
   through constructor payloads, in a component of two or more or naming
   themselves.  An edge out of an exempt instance leads into one of its
   type arguments, a proper part of its type, so no cycle is exempt
   throughout. *)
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
  let exempt datatype = (Datatype_map.find datatype declared).exempt in
  List.fold_left
    (fun boxed component ->
      match List.filter (fun member -> not (exempt member)) component with
      | _ when not (cyclic component) -> boxed
      | [] -> Internal_error.unlocated "a cycle of exempt instances alone"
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

(* The number of the first constructor that is nullary, given whether
   each is, in declaration order. *)
let first_nullary is_nullary =
  let rec from number = function
    | [] -> None
    | here :: rest -> if here then Some number else from (number + 1) rest
  in
  from 0 is_nullary

(* A payload that is one non-nullable reference. *)
let one_reference = function
  | [ Reference ] -> true
  | [] | (Scalar | Reference | Nullable_reference) :: _ -> false

(* Step 5's two payloads that are together one non-nullable reference:
   one constructor nullary and the other that reference, in either order.
   The nullary one is null, by its number. *)
let niche = function
  | [ first; second ] ->
      if nullary first && one_reference second then Some 0
      else if one_reference first && nullary second then Some 1
      else None
  | [] | [ _ ] | _ :: _ :: _ :: _ -> None

(* [payloads]: the expanded payload of each constructor of an instance
   step 1 did not box, in declaration order (step 2). *)
let represent span payloads =
  let boxed () =
    Boxed
      {
        null = first_nullary (List.map nullary payloads);
        constructor_count = List.length payloads;
      }
  in
  match payloads with
  | [] -> Internal_error.at span "a datatype instance with no constructor"
  | [ payload ] ->
      if fits payload then Flat { tagged = false; payload } else boxed ()
  | _ :: _ :: _ when List.for_all nullary payloads -> Enumeration
  | _ :: _ :: _ -> (
      match niche payloads with
      | Some null -> Nullable { null }
      | None ->
          let weak_payloads = List.map weak payloads in
          let widest =
            List.fold_left
              (fun widest payload ->
                if List.length payload > List.length widest then payload
                else widest)
              [] weak_payloads
          in
          if fits widest && List.for_all (agree widest) weak_payloads then
            Flat { tagged = true; payload = widest }
          else boxed ())

(* Step 2's "a constructor whose payload has no slots counts as nullary",
   decided without expanding the payload (spec/layout's [occupies]): the
   words of a boxed instance depend on whether it has a nullary
   constructor, and its payloads may hold it.  A leaf occupies a word
   when it is a scalar, a ref, an array or a vector (one reference
   word), an instance step 1 boxes, an instance of two or
   more constructors, or one of one constructor with a payload leaf that
   occupies one.  The recursion passes only through instances step 1 did
   not box, which form no cycle; [known] keeps each answer. *)
let occupancy declared boxed =
  let known = ref Datatype_map.empty in
  let rec occupies (leaf : Core_type.leaf) =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ -> true
    | Datatype datatype -> (
        match Datatype_map.find_opt datatype !known with
        | Some answer -> answer
        | None ->
            let declaration : Core_ir.datatype_declaration =
              Datatype_map.find datatype declared
            in
            let one_constructor_occupies () =
              match declaration.constructors with
              | [ only ] -> List.exists occupies only.payload_types
              | [] | _ :: _ :: _ -> true
            in
            let answer =
              Datatype_set.mem datatype boxed || one_constructor_occupies ()
            in
            known := Datatype_map.add datatype answer !known;
            answer)
  in
  occupies

let representation t datatype =
  match Datatype_map.find_opt datatype t.representations with
  | Some representation -> representation
  | None ->
      Internal_error.at
        (Core_type.datatype_span datatype)
        "a datatype instance layout was not given"

let constructor_declaration t datatype number =
  let span = Core_type.datatype_span datatype in
  match Datatype_map.find_opt datatype t.constructors with
  | None -> Internal_error.at span "a datatype instance was not declared"
  | Some constructors ->
      if number >= 0 && number < Array.length constructors then
        constructors.(number)
      else Internal_error.at span "a constructor number out of range"

(* Step 2: the expanded payload of a constructor, its leaves' words in
   order.  Once every instance is represented this needs no recursion
   through the payload: a boxed payload instance is one word. *)
let expansion t datatype number =
  List.concat_map
    (leaf_words (representation t))
    (constructor_declaration t datatype number).payload_types

(* Step 6 and "Object layout": the payload of a boxed constructor's object
   is its expanded payload, the tag being the shape's and not a payload
   word; a constructor without payload words builds no object. *)
let object_words t datatype number =
  match representation t datatype with
  | Boxed _ -> (
      match expansion t datatype number with
      | [] -> None
      | words -> Some words)
  | Enumeration | Nullable _ | Flat _ ->
      Internal_error.at
        (Core_type.datatype_span datatype)
        "an object asked of a datatype that is not boxed"

(* Limits: "A type whose boxed representation would exceed 256 payload
   words is rejected at compile time", the first such constructor in
   declaration order. *)
let oversized t (declaration : Core_ir.datatype_declaration) =
  match representation t declaration.declared with
  | Enumeration | Nullable _ | Flat _ -> None
  | Boxed _ ->
      List.find_map
        (fun (number, (constructor : Core_ir.constructor_declaration)) ->
          let words =
            List.length (expansion t declaration.declared number)
          in
          if words > max_object_payload_words then
            Some
              {
                datatype = declaration.declared;
                constructor = constructor.constructor_name;
                words;
              }
          else None)
        (List.mapi (fun number c -> (number, c)) declaration.constructors)

let program declarations =
  let declared =
    List.fold_left
      (fun declared (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared declaration declared)
      Datatype_map.empty declarations
  in
  let boxed = recursive declared in
  let occupies = occupancy declared boxed in
  let laid_out = ref Datatype_map.empty in
  let rec representation_of datatype =
    match Datatype_map.find_opt datatype !laid_out with
    | Some representation -> representation
    | None ->
        let declaration = Datatype_map.find datatype declared in
        let representation =
          if Datatype_set.mem datatype boxed then
            let carries (constructor : Core_ir.constructor_declaration) =
              List.exists occupies constructor.payload_types
            in
            Boxed
              {
                null =
                  first_nullary
                    (List.map
                       (fun constructor -> not (carries constructor))
                       declaration.constructors);
                constructor_count = List.length declaration.constructors;
              }
          else
            represent
              (Core_type.datatype_span datatype)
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
  let constructors =
    Datatype_map.map
      (fun (declaration : Core_ir.datatype_declaration) ->
        Array.of_list declaration.constructors)
      declared
  in
  let t = { representations = !laid_out; constructors; declarations } in
  match List.find_map (oversized t) declarations with
  | Some too_large -> Error too_large
  | None -> Ok t

let declarations t = t.declarations

let null_constructor t datatype =
  match representation t datatype with
  | Nullable { null } -> Some null
  | Boxed { null; _ } -> null
  | Enumeration | Flat _ -> None

let words t leaf = leaf_words (representation t) leaf

let count t leaves =
  List.fold_left (fun sum leaf -> sum + List.length (words t leaf)) 0 leaves
