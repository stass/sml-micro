(* Sendable: the sendable check.  It reads the type, not its leaves alone: a
   [string], a [bits] value and a [bytes] value have the same leaves, and a
   record's fields have names only in the type.

   The check first expands the type into a [tree] of what the codec writes
   and what a decode creates, refusing a part no message holds and stopping
   at the bounds of a canonical form, so a type whose expansion is
   exponential costs no more than the bound.  Then it computes the figures
   from the tree. *)

type step = Sendable_types.step
type part = Sendable_types.part
type refusal = Sendable_types.refusal
type figures = Sendable_types.figures

exception Refused of refusal

(* ---- The tree ---- *)

(* The bytes and words that the elements of a counted object add beside it:
   [words] words for each element, or for each few packed ones, whose
   encoding takes [least] to [most] bytes. *)
type growth = { words : int; least : int; most : int }

type tree =
  | Leaf of Codec.leaf  (* no object, a fixed number of bytes *)
  | Counted of {
      count : Codec.leaf;
      words : int;
      part_filled : int;
      growth : growth option;
    }
      (* one object after a count: [words] words with a count of zero, and
         [part_filled] more, one or none, that its elements can need beyond
         their growth *)
  | Product of tree list
  | Sum of { tag_bytes : int; constructors : constructor list }

and constructor = {
  name : string;
  payload : tree option;
  object_words : int option;
      (* of the object that holds the payload, if it is one, header included *)
}

let bytes leaf = (Codec.leaf_info leaf).bytes

(* ---- Figures ----

   A choice is one constructor for every datatype a value passes through.
   Its [amounts] are those of a value with every count zero. *)

type amounts = {
  words : int;
  objects : int;
  bytes : int;
  part_filled : int;  (* of its counted objects *)
}

let none = { words = 0; objects = 0; bytes = 0; part_filled = 0 }

(* A choice weighed: its weight, whether it holds an object, and those of its
   constructors that hold one, outermost first. *)
type choice = { weight : int; holds : bool; by : string list }

(* The heaviest choice, and the heaviest of those that hold an object of the
   growth asked for, if one does. *)
type heaviest = { any : choice; growing : choice option }

let heavier (a : choice) b = if b.weight > a.weight then b else a

let heavier_growing a b =
  match (a, b) with
  | Some a, Some b -> Some (heavier a b)
  | (Some _ as one), None | None, one -> one

(* Two values in a row.  Where one of the two must grow, the other is any
   choice. *)
let beside a b =
  let join (a : choice) (b : choice) =
    {
      weight = a.weight + b.weight;
      holds = a.holds || b.holds;
      by = a.by @ b.by;
    }
  in
  {
    any = join a.any b.any;
    growing =
      heavier_growing
        (Option.map (fun growing -> join growing b.any) a.growing)
        (Option.map (join a.any) b.growing);
  }

let either a b =
  {
    any = heavier a.any b.any;
    growing = heavier_growing a.growing b.growing;
  }

let without_object weight =
  { any = { weight; holds = false; by = [] }; growing = None }

(* The heaviest choices of [tree], [weigh] giving the weight of a choice's
   amounts.  [weigh] is linear, so the heaviest choice of a product is the
   heaviest of each component, and no walk visits the choices one by one. *)
let rec heaviest weigh ~grown tree =
  match tree with
  | Leaf leaf -> without_object (weigh { none with bytes = bytes leaf })
  | Counted { count; words; part_filled; growth } ->
      let weight =
        weigh { words; objects = 1; bytes = bytes count; part_filled }
      in
      let one = { weight; holds = true; by = [] } in
      let grows = Option.is_some grown && growth = grown in
      { any = one; growing = (if grows then Some one else None) }
  | Product components ->
      List.fold_left
        (fun before component ->
          beside before (heaviest weigh ~grown component))
        (without_object 0) components
  | Sum { tag_bytes; constructors } -> (
      match List.map (alternative weigh ~grown ~tag_bytes) constructors with
      | [] -> without_object 0
      | first :: rest -> List.fold_left either first rest)

and alternative weigh ~grown ~tag_bytes { name; payload; object_words } =
  let boxed = Option.is_some object_words in
  let own =
    weigh
      {
        words = Option.value object_words ~default:0;
        objects = (if boxed then 1 else 0);
        bytes = tag_bytes;
        part_filled = 0;
      }
  in
  let built (inner : choice) =
    let holds = boxed || inner.holds in
    {
      weight = own + inner.weight;
      holds;
      by = (if holds then name :: inner.by else []);
    }
  in
  let inner =
    match payload with
    | None -> without_object 0
    | Some payload -> heaviest weigh ~grown payload
  in
  { any = built inner.any; growing = Option.map built inner.growing }

let most weigh tree = (heaviest weigh ~grown:None tree).any
let smallest tree = -(most (fun amounts -> -amounts.bytes) tree).weight
let largest_fixed tree = (most (fun amounts -> amounts.bytes) tree).weight

(* The growths of the counted objects of [tree], each once. *)
let growths tree =
  let rec collect found = function
    | Leaf _ | Counted { growth = None; _ } -> found
    | Counted { growth = Some growth; _ } ->
        if List.mem growth found then found else growth :: found
    | Product components -> List.fold_left collect found components
    | Sum { constructors; _ } ->
        List.fold_left
          (fun found { payload; _ } ->
            match payload with
            | None -> found
            | Some payload -> collect found payload)
          found constructors
  in
  List.rev (collect [] tree)

(* The most, over the choices, of [fixed] and what the rest of [room] adds:

     fixed + floor ((room - spent) * gain / cost)

   for the choice's growth of the best rate, [gain] units of the figure for
   each [cost] units of the room; or [fixed] alone, for a choice that does
   not grow or has spent the room.  For one growth the sum times [cost] is
   linear in the amounts, so one walk finds its heaviest choice.  A choice
   past the room weighs less there than its [fixed], and so does the
   quotient, however a negative one is rounded; the first walk, which weighs
   [fixed] alone, has it already. *)
let filled tree ~room ~fixed ~spent ~gain ~cost =
  List.fold_left
    (fun found growth ->
      let gain = gain growth and cost = cost growth in
      let weigh amounts = (fixed amounts * cost) - (spent amounts * gain) in
      match (heaviest weigh ~grown:(Some growth) tree).growing with
      | None -> found
      | Some choice ->
          let weight = (choice.weight + (room * gain)) / cost in
          heavier found { choice with weight })
    (most fixed tree) (growths tree)

(* The room is the message limit, and an object grows by words for bytes. *)
let most_words tree ~limit =
  filled tree ~room:limit
    ~fixed:(fun amounts -> amounts.words + amounts.part_filled)
    ~spent:(fun amounts -> amounts.bytes)
    ~gain:(fun growth -> growth.words)
    ~cost:(fun growth -> growth.least)

(* The room is the bound on words, and an encoding grows by bytes for
   words. *)
let most_bytes tree =
  filled tree ~room:Codec.table_slots
    ~fixed:(fun amounts -> amounts.bytes)
    ~spent:(fun amounts -> amounts.words)
    ~gain:(fun growth -> growth.most)
    ~cost:(fun growth -> growth.words)

(* ---- Expansion of a type ---- *)

type cx = {
  program : Mono.t;
  at : Mono.place;
  span : Span.t;
  mutable nodes : int;  (* of the canonical form, so far *)
}

(* Where the walk stands: the steps from the type to here, innermost first;
   the level of the canonical form; the datatype instances it is inside; and
   whether a vector's element holds what is here. *)
type here = {
  steps : step list;
  level : int;
  inside : Core_type.datatype list;
  in_vector : bool;
}

let refuse here (part : part) =
  raise (Refused (Holds { part; place = List.rev here.steps }))

(* One node of the canonical form. *)
let count_node cx here =
  if here.level > Codec.form_levels then refuse here Too_many_levels;
  cx.nodes <- cx.nodes + 1;
  if cx.nodes > Codec.form_nodes then refuse here Too_many_nodes

let below here (step : step) =
  { here with steps = step :: here.steps; level = here.level + 1 }

(* The fewest bytes that number [count] constructors. *)
let tag_bytes count =
  let rec from bytes =
    if 1 lsl (8 * bytes) >= count then bytes else from (bytes + 1)
  in
  from 0

let slot_bytes = Codec.slot_bytes

(* A byte string or a vector of packed elements: its count is a word of the
   object, and each word after it holds [Codec.slot_bytes] bytes, the last
   one fewer. *)
let packed_object count =
  Counted
    {
      count;
      words = Codec.object_header_words + Codec.count_words;
      part_filled = 1;
      growth = Some { words = 1; least = slot_bytes; most = slot_bytes };
    }

let vector_object (element : Layout.element) tree =
  match element with
  | Packed _ -> packed_object Vector
  | Run [] ->
      Counted
        {
          count = Vector;
          words = Codec.object_header_words + Codec.count_words;
          part_filled = 0;
          growth = None;
        }
  (* An element with a slot has a byte on the wire: its slots are those of
     its leaves and tags. *)
  | Run (_ :: _ as run) ->
      Counted
        {
          count = Vector;
          words = Codec.object_header_words;
          part_filled = 0;
          growth =
            Some
              {
                words = List.length run;
                least = smallest tree;
                most = largest_fixed tree;
              };
        }

(* The leaves of [ty], a type inside the message type.  One past the bounds
   of a type is past those of a canonical form, or names the excess only in
   arguments that no value holds. *)
let leaves cx here ty =
  match Mono.leaves_within cx.program cx.at cx.span ty with
  | Some leaves -> leaves
  | None -> refuse here Too_many_nodes

let integer_leaf : Types.integer -> Codec.leaf = function
  | I8 -> I8
  | I16 -> I16
  | I32 -> I32
  | I64 -> I64
  | U8 -> U8
  | U16 -> U16
  | U32 -> U32
  | U64 -> U64

let rec expand cx here ty =
  count_node cx here;
  match Types.revealed_view ty with
  | Variable _ ->
      Internal_error.at cx.span "a message type with a type variable"
  | Function _ -> refuse here Function
  | Tuple [] -> Leaf Unit
  | Tuple components ->
      Product
        (List.mapi
           (fun i component ->
             expand cx (below here (Component (i + 1))) component)
           components)
  | Record fields ->
      Product
        (List.map
           (fun ({ label; field_ty } : Types.field) ->
             expand cx (below here (Field label)) field_ty)
           fields)
  | Constructed { tycon; args } -> (
      match (tycon, args) with
      | Builtin (Integer integer), _ -> Leaf (integer_leaf integer)
      | Builtin (Float F32), _ -> Leaf F32
      | Builtin (Float F64), _ -> Leaf Real
      | Builtin Char, _ -> Leaf Char
      | Builtin Bool, _ ->
          sum cx here ~object_words:(fun _ -> None)
            [ (Constructor.bool_false.name, None);
              (Constructor.bool_true.name, None) ]
      | Builtin Bytes, _ ->
          if here.in_vector then refuse here Object_in_vector
          else packed_object Bytes
      | Builtin Vector, [ element ] -> vector cx here element
      | Builtin Vector, ([] | _ :: _ :: _) ->
          Internal_error.at cx.span "a vector type of another arity than one"
      | Builtin String, _ -> refuse here Text
      | Builtin Bits, _ -> refuse here Bits
      | Builtin Ref, _ -> refuse here Ref
      | Builtin Array, _ -> refuse here Array
      | Datatype datatype, _ when Types.constructors datatype = [] ->
          refuse here (Runtime_value (Types.tycon_name tycon))
      | (Builtin (List | Option | Result) | Datatype _), _ ->
          datatype cx here ty tycon args
      | Abstract _, _ ->
          Internal_error.at cx.span "an abstract type after its seal is read")

and vector cx here element =
  if here.in_vector then refuse here Object_in_vector;
  let tree = expand cx { (below here Element) with in_vector = true } element in
  let leaves = leaves cx here element in
  vector_object (Layout.element (Mono.layout cx.program) leaves) tree

and datatype cx here ty tycon args =
  let instance =
    match leaves cx here ty with
    | [ Datatype instance ] -> instance
    | []
    | [ ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _
        | Owner | Function _ ) ]
    | _ :: _ :: _ ->
        Internal_error.at cx.span "a datatype of other leaves than its own"
  in
  if List.exists (Core_type.same_datatype instance) here.inside then
    refuse here (Recursive (Types.tycon_name tycon));
  let layout = Mono.layout cx.program in
  let object_words number =
    match Layout.placement layout instance number with
    | In_slots | Image_singleton -> None
    | Object_built ->
        Some
          (Codec.object_header_words
          + List.length (Layout.expansion layout instance number))
  in
  sum cx
    { here with inside = instance :: here.inside }
    ~object_words
    (Mono.constructors cx.program cx.span tycon args)

(* A datatype: its constructors, each by its name and the type of its
   payload, with the words of the object that holds a value of the one so
   numbered, if one does. *)
and sum cx here ~object_words constructors =
  let constructor number (name, payload) =
    (* The constructor's node stands between the datatype's and its
       payload's, and is no step of its own. *)
    let node = { here with level = here.level + 1 } in
    count_node cx node;
    let inner = below node (Payload name) in
    let object_words = object_words number in
    if Option.is_some object_words && here.in_vector then
      refuse inner Object_in_vector;
    { name; payload = Option.map (expand cx inner) payload; object_words }
  in
  Sum
    {
      tag_bytes = tag_bytes (List.length constructors);
      constructors = List.mapi constructor constructors;
    }

(* ---- The check ---- *)

let figures_of cx ty ~limit : figures =
  let whole = { steps = []; level = 1; inside = []; in_vector = false } in
  let tree = expand cx whole ty in
  let slots = Layout.count (Mono.layout cx.program) (leaves cx whole ty) in
  if slots > Codec.sendable_slots then raise (Refused (Too_many_slots slots));
  let { weight = objects; by; _ } = most (fun a -> a.objects) tree in
  if objects > Codec.decoded_objects then
    raise (Refused (Too_many_objects { objects; by }));
  let { weight = words; by; _ } = most_words tree ~limit in
  if words > Codec.table_slots then
    raise (Refused (Too_many_words { words; limit; by }));
  let smallest = smallest tree in
  if smallest > limit then raise (Refused (Beyond_limit { smallest; limit }));
  { slots; objects; words; smallest; largest = (most_bytes tree).weight }

let check program at span ty ~limit =
  match figures_of { program; at; span; nodes = 0 } ty ~limit with
  | figures -> Ok figures
  | exception Refused refusal -> Error refusal

(* ---- Diagnostics ---- *)

let part_text : part -> string = function
  | Function -> "a function"
  | Ref -> "a ref"
  | Array -> "an array"
  | Text -> "a string; send its bytes, String.toBytes"
  | Bits -> "a bits value"
  | Runtime_value name ->
      Printf.sprintf "a %s, which only the process that has it can use" name
  | Recursive name ->
      Printf.sprintf "a value of the recursive datatype %s" name
  | Object_in_vector ->
      Printf.sprintf
        "a vector whose element is an object, so its objects grow in number \
         with its length and a message has at most %d"
        Codec.decoded_objects
  | Too_many_nodes ->
      Printf.sprintf
        "more than %d nodes, each constructor and each use of a type counted"
        Codec.form_nodes
  | Too_many_levels ->
      Printf.sprintf "types nested more than %d deep" Codec.form_levels

let step_text : step -> string = function
  | Component n -> Printf.sprintf "component %d" n
  | Field label -> Printf.sprintf "field %s" label
  | Payload name -> Printf.sprintf "the payload of %s" name
  | Element -> "the element"

(* The most steps or constructors a diagnostic names. *)
let shown = 8

let sequence texts =
  let named = List.filteri (fun i _ -> i < shown) texts in
  let rest = List.length texts - List.length named in
  String.concat ", " named
  ^ if rest > 0 then Printf.sprintf " and %d more" rest else ""

let place_text = function
  | [] -> ""
  | place -> Printf.sprintf ", at %s" (sequence (List.map step_text place))

let by_text = function
  | [] -> ""
  | by -> Printf.sprintf ", as a value built with %s does" (sequence by)

let reason_text : refusal -> string = function
  | Holds { part; place } ->
      Printf.sprintf "it holds %s%s" (part_text part) (place_text place)
  | Too_many_slots slots ->
      Printf.sprintf
        "it takes %d slots and a message at most %d; a datatype that wraps it \
         takes one"
        slots Codec.sendable_slots
  | Too_many_objects { objects; by } ->
      Printf.sprintf "it can hold %d objects and a message at most %d%s"
        objects Codec.decoded_objects (by_text by)
  | Too_many_words { words; limit; by } ->
      Printf.sprintf
        "within the message limit of %d bytes it can decode to %d words of \
         objects and a message to at most %d%s"
        limit words Codec.table_slots (by_text by)
  | Beyond_limit { smallest; limit } ->
      Printf.sprintf
        "its smallest value takes %d bytes, more than the message limit of %d"
        smallest limit

let describe ty refusal =
  Printf.sprintf "a value of type %s cannot be a message: %s"
    (String.concat "" (Types.describe [ ty ]))
    (reason_text refusal)
