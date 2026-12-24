(* Layout: the words of every leaf type.  The normative
   form is spec/layout, whose steps the comments name.

   Data flow.  [program] first finds the instances that step 1 boxes,
   from the declarations alone ([on_cycle]): the instances of
   declarations that are not exempt in a strongly connected component of
   the graph of payloads that has a cycle; and, in the graph that also
   looks through refs, those on a cycle through a ref, which step 3 calls
   linked if a payload has two words or more.  Then it represents each
   instance on demand ([representation_of]), expanding the payload of
   each constructor into words and representing a payload instance first;
   a boxed instance's null constructor is found by occupancy
   ([occupies]), without expanding its payloads.  Once every instance is
   represented, a boxed constructor's shape is its expansion
   ([constructor_shape]), and [program] refuses the first whose object
   exceeds the limit of a shape with a reference bitmap ([oversized]).
   [shapes] then answers, on request, the shape of every object: the
   constructors' and those of the ref, array and vector types it is
   given, read from the words above and from object.dl's bounds as the
   generated Image module carries them, and numbers them: a shape's ID is
   its position after the built-in shapes, the one map from subject to ID
   ([shapes], [shape_id]), so a vector names its array by that ID.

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
  stored_into : int list Datatype_map.t;
      (* the constructors of each instance that have a flat ref *)
}

type too_large = {
  datatype : Core_type.datatype;
  constructor : string;
  words : int;
}

(* spec/layout's bound flat_payload_slots: "no payload needs more than
   three slots" (step 3). *)
let max_flat_payload = 3

(* The same bound of a datatype on a cycle through a ref: with a payload of
   "two slots or more" it is linked, and so boxed (step 3). *)
let max_flat_payload_through_ref = 1

let max_object_payload_words = Image.object_payload_words

let representation_words = function
  | Enumeration -> [ Scalar ]
  | Nullable _ | Boxed { null = Some _; _ } -> [ Nullable_reference ]
  | Boxed { null = None; _ } -> [ Reference ]
  | Flat { tagged = true; payload } -> Scalar :: payload
  | Flat { tagged = false; payload } -> payload

let leaf_words representation_of (leaf : Core_type.leaf) =
  match leaf with
  | Integer (I64 | U64) | Float F64 | Writer -> [ Scalar; Scalar ]
  | Integer (I8 | I16 | I32 | U8 | U16 | U32) | Float F32 | Bool | Char -> [ Scalar ]
  | Datatype datatype -> representation_words (representation_of datatype)
  | Ref _ | Array _ | Vector _ | Owner | Function _ -> [ Reference ]

(* Steps 1 and 3: cycles *)

(* The two graphs of payloads.  An object holds its leaves apart from the
   value that refers to it, so step 1 looks through none; step 3 looks
   through a ref, the object a linked structure is changed in. *)
type graph = Payloads | Payloads_and_refs

(* An edge of a graph: the instance a payload reaches, and whether inside a
   ref. *)
type edge = { reached : Core_type.datatype; in_ref : bool }

let payload_edges graph (declaration : Core_ir.datatype_declaration) =
  let rec edges ~in_ref (leaf : Core_type.leaf) =
    match leaf with
    | Datatype reached -> [ { reached; in_ref } ]
    | Ref held -> (
        match graph with
        | Payloads -> []
        | Payloads_and_refs -> List.concat_map (edges ~in_ref:true) held)
    | Integer _ | Float _ | Bool | Char | Array _ | Vector _ | Owner | Writer
    | Function _ ->
        []
  in
  List.concat_map
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.concat_map (edges ~in_ref:false) constructor.payload_types)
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

(* The instances of declarations that are not exempt on a cycle of [graph],
   one through a ref where [graph] looks through refs.  A cycle takes an
   edge inside a component, and any edge inside a component lies on a cycle
   through each of its members.  An edge out of an exempt instance leads
   into one of its type arguments, a proper part of its type, so no cycle
   is exempt throughout. *)
let on_cycle graph (declared : Core_ir.datatype_declaration Datatype_map.t) =
  let edges datatype =
    match Datatype_map.find_opt datatype declared with
    | Some declaration -> payload_edges graph declaration
    | None ->
        Internal_error.at
          (Core_type.datatype_span datatype)
          "a payload names a datatype instance with no declaration"
  in
  let search =
    {
      successors = (fun datatype -> List.map (fun edge -> edge.reached) (edges datatype));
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
  let cyclic component =
    let members = Datatype_set.of_list component in
    let closes { reached; in_ref } =
      Datatype_set.mem reached members
      && match graph with Payloads -> true | Payloads_and_refs -> in_ref
    in
    List.exists (fun member -> List.exists closes (edges member)) component
  in
  let exempt datatype =
    match ((Datatype_map.find datatype declared).exemption, graph) with
    | Exempt, (Payloads | Payloads_and_refs) | Exempt_outside_refs, Payloads ->
        true
    | Exempt_outside_refs, Payloads_and_refs
    | Not_exempt, (Payloads | Payloads_and_refs) ->
        false
  in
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

let fits ~through_ref payload =
  List.length payload
  <= if through_ref then max_flat_payload_through_ref else max_flat_payload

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
   step 1 did not box, in declaration order (step 2); [through_ref]: it
   reaches itself through a ref. *)
let represent span ~through_ref payloads =
  let boxed () =
    Boxed
      {
        null = first_nullary (List.map nullary payloads);
        constructor_count = List.length payloads;
      }
  in
  let fits = fits ~through_ref in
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
   when it is a scalar, a ref, an array, a vector or a view's owner (one
   reference word), an instance step 1 boxes, an instance of two or
   more constructors, or one of one constructor with a payload leaf that
   occupies one.  The recursion passes only through instances step 1 did
   not box, which form no cycle; [known] keeps each answer. *)
let occupancy declared boxed =
  let known = ref Datatype_map.empty in
  let rec occupies (leaf : Core_type.leaf) =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
    | Function _ ->
        true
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

(* ---------------------------------------------------------------- shapes *)

type subject =
  | Constructor of Core_type.datatype * int
  | Object of Core_type.leaf
  | Closure of Core_name.func
type packed_width = One_byte | Two_bytes
type element = Packed of packed_width | Run of word list

type description =
  | Bitmap of word list
  | Element of element
  | Named_array of { array : int }

type shape = { subject : subject; kind : Image.shape_kind; description : description }
type oversized = Ref_cell of Core_type.leaf | Closure_captures
type too_large_object = { oversized : oversized; words : int; span : Span.t }
type number_role = Tag | Value | Shape

type placement = In_slots | Object_built | Image_singleton

let packed_bytes = function One_byte -> 1 | Two_bytes -> 2

(* Step 6 and "Object layout": the shape of constructor [number] of a
   boxed datatype, other than its null constructor, whose payload is its
   expanded payload, the tag being the shape's and not a payload word.  A
   constructor without payload words has a shape of no payload: an image
   singleton, a header alone. *)
let constructor_shape t datatype number =
  let stored_into =
    List.mem number (Option.value (Datatype_map.find_opt datatype t.stored_into) ~default:[])
  in
  match representation t datatype with
  | Boxed { null; _ } when null <> Some number ->
      Some
        {
          subject = Constructor (datatype, number);
          kind = (if stored_into then Shape_kind_cell else Shape_kind_constructor);
          description = Bitmap (expansion t datatype number);
        }
  | Boxed _ | Enumeration | Nullable _ | Flat _ -> None

(* Limits: "A type whose boxed representation would exceed 256 payload
   words is rejected at compile time", the first such constructor in
   declaration order. *)
let oversized t (declaration : Core_ir.datatype_declaration) =
  List.find_map
    (fun (number, (constructor : Core_ir.constructor_declaration)) ->
      match constructor_shape t declaration.declared number with
      | Some { description = Bitmap words; _ }
        when List.length words > max_object_payload_words ->
          Some
            {
              datatype = declaration.declared;
              constructor = constructor.constructor_name;
              words = List.length words;
            }
      | Some { description = Bitmap _ | Element _ | Named_array _; _ } | None ->
          None)
    (List.mapi (fun number c -> (number, c)) declaration.constructors)

let program declarations =
  let declared =
    List.fold_left
      (fun declared (declaration : Core_ir.datatype_declaration) ->
        Datatype_map.add declaration.declared declaration declared)
      Datatype_map.empty declarations
  in
  let boxed = on_cycle Payloads declared in
  let through_ref = on_cycle Payloads_and_refs declared in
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
              ~through_ref:(Datatype_set.mem datatype through_ref)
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
  let t =
    { representations = !laid_out; constructors; declarations; stored_into = Datatype_map.empty }
  in
  match List.find_map (oversized t) declarations with
  | Some too_large -> Error too_large
  | None -> Ok t

let declarations t = t.declarations

let with_flat_ref t ({ datatype; index } : Core_ir.constructor) field =
  let contents number (leaf : Core_type.leaf) =
    match leaf with
    | _ when number <> field -> leaf
    | Ref [ contents ] -> contents
    | Ref ([] | _ :: _ :: _) | Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner | Writer
      | Function _ ->
        Internal_error.at (Core_type.datatype_span datatype)
          ("a flat ref of type " ^ Core_type.text leaf)
  in
  let flattened number (constructor : Core_ir.constructor_declaration) =
    if number <> index then constructor
    else { constructor with payload_types = List.mapi contents constructor.payload_types }
  in
  let declaration (declaration : Core_ir.datatype_declaration) =
    if Core_type.same_datatype declaration.declared datatype then
      { declaration with constructors = List.mapi flattened declaration.constructors }
    else declaration
  in
  let flat =
    { t with
      constructors = Datatype_map.update datatype (Option.map (Array.mapi flattened)) t.constructors;
      declarations = List.map declaration t.declarations;
      stored_into =
        Datatype_map.update datatype
          (fun found -> Some (index :: Option.value found ~default:[]))
          t.stored_into }
  in
  if List.length (expansion flat datatype index) > max_object_payload_words then None else Some flat

let null_constructor t datatype =
  match representation t datatype with
  | Nullable { null } -> Some null
  | Boxed { null; _ } -> null
  | Enumeration | Flat _ -> None

let words t leaf = leaf_words (representation t) leaf

let count t leaves =
  List.fold_left (fun sum leaf -> sum + List.length (words t leaf)) 0 leaves

(* Step 7: where a constructor's number is stored, if anywhere. *)
let number_role t datatype number =
  match representation t datatype with
  | Flat { tagged = true; _ } -> Some Tag
  | Enumeration -> Some Value
  | Boxed { null; _ } when null <> Some number -> Some Shape
  | Boxed _ | Flat { tagged = false; _ } | Nullable _ -> None

(* A constructor has an object exactly when it has a shape, and that
   object is a singleton exactly when the shape has no payload word. *)
let placement t datatype number =
  match constructor_shape t datatype number with
  | None -> In_slots
  | Some { description = Bitmap []; _ } -> Image_singleton
  | Some { description = Bitmap (_ :: _) | Element _ | Named_array _; _ } ->
      Object_built

(* "Object layout": an element is packed at one or two bytes when it is an
   8- or 16-bit integer or a [char], its one leaf (spec/layout's [packing]); any other is
   a run of its words, none for an element of no slot. *)
let element t leaves =
  match (leaves : Core_type.leaf list) with
  | [ (Integer (U8 | I8) | Char) ] -> Packed One_byte
  | [ Integer (U16 | I16) ] -> Packed Two_bytes
  | [
      ( Integer (I32 | U32 | I64 | U64)
      | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
      | Function _ );
    ]
  | [] | _ :: _ :: _ ->
      Run (List.concat_map (words t) leaves)

module Subject_map = Map.Make (struct
  type t = subject

  let compare a b =
    match (a, b) with
    | Constructor (d, n), Constructor (e, m) ->
        let order = Core_type.compare_datatype d e in
        if order <> 0 then order else Int.compare n m
    | Object a, Object b -> Core_type.compare a b
    | Closure a, Closure b -> Core_name.compare_func a b
    | Constructor _, (Object _ | Closure _) | Object _, Closure _ -> -1
    | Object _, Constructor _ | Closure _, (Constructor _ | Object _) -> 1
end)

module Leaf_set = Set.Make (struct
  type t = Core_type.leaf

  let compare = Core_type.compare
end)

(* The shape of object type [leaf]; a vector's names its array type by the
   shape ID [id] gives it. *)
let object_shape t id (leaf : Core_type.leaf) =
  let (kind : Image.shape_kind), leaves =
    match leaf with
    | Ref leaves -> (Shape_kind_cell, leaves)
    | Array leaves -> (Shape_kind_array, leaves)
    | Vector leaves -> (Shape_kind_vector, leaves)
    | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer | Function _ ->
        Internal_error.unlocated "a shape asked of a type that is no object"
  in
  (* object.dl's [described] says how a kind's payload is read. *)
  let description =
    match (Image.shape_kind_info kind).described with
    | Description_bitmap -> Bitmap (List.concat_map (words t) leaves)
    | Description_element -> Element (element t leaves)
    | Description_named_array ->
        Named_array { array = id (Object (Core_type.Array leaves)) }
  in
  { subject = Object leaf; kind; description }

(* The object types [roots] name, each before the object types inside it,
   closed under elements and under the array a vector freezes ("Vectors":
   the vector shape names the array shape it freezes), each once, in the
   order first reached, with the position of the root that reached it
   first.  A view's owner names none: the object it refers to has a
   built-in shape. *)
let object_types roots =
  let inside : Core_type.leaf -> Core_type.leaf list = function
    | Ref leaves | Array leaves -> leaves
    | Vector leaves -> leaves @ [ Core_type.Array leaves ]
    | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer | Function _ -> []
  in
  let rec visit span (seen, order) (leaf : Core_type.leaf) =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer | Function _ ->
        (seen, order)
    | Ref _ | Array _ | Vector _ ->
        if Leaf_set.mem leaf seen then (seen, order)
        else
          List.fold_left (visit span)
            (Leaf_set.add leaf seen, (leaf, span) :: order)
            (inside leaf)
  in
  List.rev
    (snd
       (List.fold_left
          (fun found (leaf, span) -> visit span found leaf)
          (Leaf_set.empty, []) roots))

(* The shape of ID i is [by_index.(i - Image.builtin_shapes)], and [ids]
   maps its subject back to i: the one numbering of the program's shapes. *)
type shapes = { by_index : shape array; ids : int Subject_map.t }

(* The shape of the closures of closure code [func]: its payload is the
   words of its captured parameters, in order, which its code reads from
   the closure on entry. *)
let closure_shape t (func : Core_ir.func) =
  let captured =
    match Core_check.split_by_capture func func.parameters with
    | Some (_, captures) -> List.concat captures
    | None -> Internal_error.unlocated "closure code with fewer parameters than captured leaves"
  in
  let words = List.concat_map (fun var -> words t (Core_name.var_type var)) captured in
  { subject = Closure func.name; kind = Shape_kind_closure; description = Bitmap words }

(* The first of [spanned], shapes each with the span a refusal of it
   points at, whose reference bitmap would need more payload words than
   an object holds: a ref cell's span is where the program first names
   its type, a closure's where its code is written. *)
let first_too_large spanned =
  List.find_map
    (fun (shape, span) ->
      match (shape.subject, shape.description) with
      | Object cell, Bitmap words
        when List.length words > max_object_payload_words ->
          Some { oversized = Ref_cell cell; words = List.length words; span }
      | Closure _, Bitmap words
        when List.length words > max_object_payload_words ->
          Some { oversized = Closure_captures; words = List.length words; span }
      | ( (Object _ | Constructor _ | Closure _),
          (Bitmap _ | Element _ | Named_array _) ) ->
          None)
    spanned

let shapes t ~messages checked =
  let program = Core_check.program checked in
  let constructors =
    List.concat_map
      (fun (declaration : Core_ir.datatype_declaration) ->
        List.filter_map
          (constructor_shape t declaration.declared)
          (List.init (List.length declaration.constructors) Fun.id))
      t.declarations
  in
  let named = ref [] in
  Leaf_uses.iter program (fun leaf span -> named := (leaf, span) :: !named);
  let objects = object_types (List.rev_append !named messages) in
  (* Each closure's shape, with its code's span, where a refusal of it
     points. *)
  let closures =
    List.filter_map
      (fun (func : Core_ir.func) ->
        match Core_check.role checked func.name with
        | Closure -> Some (closure_shape t func, Core_name.func_span func.name)
        | Direct -> None)
      program.functions
  in
  let closure_shapes = List.map fst closures in
  (* The one numbering: the constructors, the object types, then the
     closures, from the first ID after the built-in shapes. *)
  let ids =
    Subject_map.of_seq
      (List.to_seq
         (List.mapi
            (fun index subject -> (subject, Image.builtin_shapes + index))
            (List.map (fun shape -> shape.subject) constructors
            @ List.map (fun (leaf, _) -> Object leaf) objects
            @ List.map (fun shape -> shape.subject) closure_shapes)))
  in
  let object_shapes =
    List.map
      (fun (leaf, _) ->
        object_shape t (fun subject -> Subject_map.find subject ids) leaf)
      objects
  in
  match
    first_too_large
      (List.map2 (fun shape (_, span) -> (shape, span)) object_shapes objects
      @ closures)
  with
  | Some too_large -> Error too_large
  | None ->
      Ok { by_index = Array.of_list (constructors @ object_shapes @ closure_shapes); ids }

let shape_list shapes = Array.to_list shapes.by_index

let shape_id shapes subject =
  match Subject_map.find_opt subject shapes.ids with
  | Some id -> id
  | None -> Internal_error.unlocated "a shape ID asked of a subject with no shape"

let shape_of_id shapes id =
  let index = id - Image.builtin_shapes in
  if index < 0 || index >= Array.length shapes.by_index then
    Internal_error.unlocated "a shape asked of an ID the table does not hold";
  shapes.by_index.(index)

let describe_too_large_object { oversized; words; _ } =
  match oversized with
  | Ref_cell cell ->
      Printf.sprintf
        "the type %s needs a cell of %d payload words, more than the %d a \
         ref's cell may hold"
        (Core_type.text cell) words max_object_payload_words
  | Closure_captures ->
      Printf.sprintf
        "this function value captures %d words, more than the %d a closure \
         may hold"
        words max_object_payload_words

(* "Object layout": bit i mod 32 of bitmap word i div 32 is set where
   payload word i holds a reference; one bitmap word for each 32 payload
   words or part of them. *)
let bitmap words =
  let bits = Image.bitmap_word_bits in
  let map = Array.make ((List.length words + bits - 1) / bits) 0 in
  List.iteri
    (fun index word ->
      match word with
      | Scalar -> ()
      | Reference | Nullable_reference ->
          let k = index / bits in
          map.(k) <- map.(k) lor (1 lsl (index mod bits)))
    words;
  Array.to_list map

let object_bytes words =
  (Image.object_header_words + List.length words) * Image.word_bytes

(* Structural words: a packed object, and an array whose elements occupy
   no slot, carry a count word. *)
let count_word = function
  | Packed _ | Run [] -> true
  | Run (_ :: _) -> false

let rec element_slots shapes = function
  | Bitmap _ -> None
  | Element (Packed _) -> Some 1
  | Element (Run words) -> Some (List.length words)
  | Named_array { array } ->
      element_slots shapes (shape_of_id shapes array).description

(* Limits: the largest count that fits in the element payload: bytes over
   the packed width, words over the run's, the count of an int where an
   element takes no storage. *)
let capacity = function
  | Bitmap _ | Named_array _ -> None
  | Element (Packed width) ->
      Some (Image.element_payload_bytes / packed_bytes width)
  | Element (Run []) -> Some Image.max_count
  | Element (Run words) -> Some (Image.element_payload_words / List.length words)
