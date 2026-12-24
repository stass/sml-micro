(* Sendable: the sendable check and the codec table of a type, which are one
   walk.  It reads the type, not its leaves alone: a [string], a [bits] value
   and a [bytes] value have the same leaves, and a record's fields have names
   only in the type.

   The walk expands the type into the entries of its codec table
   (Codec_table), refusing a part no message holds and stopping at the
   bounds of a canonical form, so a type whose expansion is exponential
   costs no more than the bound.  The figures are read from that table
   (Codec_figures), and a type is refused by them.  Entry point: [check]. *)

type step = Sendable_types.step
type part = Sendable_types.part
type refusal = Sendable_types.refusal
type error = Sendable_types.error
type figures = Sendable_types.figures

type t = {
  program : Mono.t;
  ty : Types.t;
  span : Span.t;
  limit : int;
  table : Codec_table.t;
  figures : figures;
}

exception Refused of refusal

(* ---- Expansion of a type ---- *)

type cx = {
  settled : Mono.t;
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

(* The leaves of [ty], a type inside the message type.  One past the bounds
   of a type is past those of a canonical form, or names the excess only in
   arguments that no value holds. *)
let leaves cx here ty =
  match Mono.leaves_within cx.settled cx.at cx.span ty with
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

let byte_string here leaf : Codec_table.t =
  if here.in_vector then refuse here Object_in_vector else [ Byte_string leaf ]

(* What a decode writes for constructor [number] of [instance], the entries
   of its payload being [run]. *)
let action layout instance number run : Codec_table.action =
  match Layout.placement layout instance number with
  | Object_built ->
      Box { payload = Layout.expansion layout instance number; run }
  | Image_singleton -> Singleton
  | In_slots when Layout.null_constructor layout instance = Some number -> Null
  | In_slots ->
      let tag =
        match Layout.number_role layout instance number with
        | Some (Tag | Value) -> 1
        | Some Shape | None -> 0
      in
      let written =
        tag + List.length (Layout.expansion layout instance number)
      in
      let slots = List.length (Layout.words layout (Datatype instance)) in
      In_place { run; unused = slots - written }

(* The entries of a datatype's slots, [runs] being its constructors with the
   entries of their payloads.  One without a tag whose value is its payload
   has no entry of its own. *)
let datatype_entries layout instance runs : Codec_table.t =
  let entry representation : Codec_table.t =
    let alternative number (constructor, run) : Codec_table.alternative =
      { constructor; action = action layout instance number run }
    in
    [
      Datatype
        {
          representation;
          layout = Layout.words layout (Datatype instance);
          alternatives = List.mapi alternative runs;
        };
    ]
  in
  match Layout.representation layout instance with
  | Flat { tagged = false; payload = _ } -> List.concat_map snd runs
  | Flat { tagged = true; payload = _ } | Enumeration -> entry Flat
  | Nullable _ -> entry Nullable
  | Boxed _ -> entry (Boxed instance)

let rec expand cx here ty : Codec_table.t =
  count_node cx here;
  match Types.revealed_view ty with
  | Variable _ ->
      Internal_error.at cx.span "a message type with a type variable"
  | Function _ -> refuse here Function
  | Tuple components ->
      List.concat
        (List.mapi
           (fun i component ->
             expand cx (below here (Component (i + 1))) component)
           components)
  | Record fields ->
      List.concat_map
        (fun ({ label; field_ty } : Types.field) ->
          expand cx (below here (Field label)) field_ty)
        fields
  | Constructed { tycon; args } -> (
      match (tycon, args) with
      | Builtin (Integer integer), _ -> [ Fixed (integer_leaf integer) ]
      | Builtin (Float F32), _ -> [ Fixed F32 ]
      | Builtin (Float F64), _ -> [ Fixed Real ]
      | Builtin Char, _ -> [ Fixed Char ]
      | Builtin Bool, _ -> bool cx here
      | Builtin Bytes, _ -> byte_string here Bytes
      | Builtin String, _ -> byte_string here String
      | Builtin Vector, [ element ] -> vector cx here element
      | Builtin Vector, ([] | _ :: _ :: _) ->
          Internal_error.at cx.span "a vector type of another arity than one"
      | Builtin Pid, _ -> [ Fixed Pid ]
      | Builtin Service, _ -> [ Fixed Service ]
      | Builtin Reply_to, _ -> [ Fixed Reply_to ]
      | Builtin Bits, _ -> refuse here Bits
      | Builtin Mailbox, _ -> refuse here Mailbox
      | Builtin (Device | Kind _), _ -> refuse here Device
      | Builtin Ref, _ -> refuse here Ref
      | Builtin Array, _ -> refuse here Array
      | Datatype _, _ when Types.is_region ty -> refuse here Region
      | Datatype datatype, _ when Types.constructors datatype = [] ->
          refuse here (Runtime_value (Types.tycon_name tycon))
      | (Builtin (List | Option | Result) | Datatype _), _ ->
          datatype cx here ty tycon args
      | Abstract _, _ ->
          Internal_error.at cx.span "an abstract type after its seal is read")

and bool cx here =
  let constructor name : Codec_table.alternative =
    count_node cx { here with level = here.level + 1 };
    { constructor = name; action = In_place { run = []; unused = 0 } }
  in
  [
    Datatype
      {
        representation = Flat;
        layout = Layout.words (Mono.layout cx.settled) Bool;
        alternatives =
          List.map constructor
            [ Constructor.bool_false.name; Constructor.bool_true.name ];
      };
  ]

and vector cx here element =
  if here.in_vector then refuse here Object_in_vector;
  let inside = { (below here Element) with in_vector = true } in
  let element_run = expand cx inside element in
  if element_run = [] then refuse here Empty_element;
  let elements = leaves cx here element in
  let description = Layout.element (Mono.layout cx.settled) elements in
  (match description with
  | Run words when List.length words > Codec.table_slots ->
      refuse inside (Too_wide_element (List.length words))
  | Run _ | Packed _ -> ());
  [ Vector { elements; description; element_run } ]

and datatype cx here ty tycon args =
  let instance =
    match leaves cx here ty with
    | [ Datatype instance ] -> instance
    | []
    | [ ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _
        | Owner | Writer | Function _ ) ]
    | _ :: _ :: _ ->
        Internal_error.at cx.span "a datatype of other leaves than its own"
  in
  if List.exists (Core_type.same_datatype instance) here.inside then
    refuse here (Recursive (Types.tycon_name tycon));
  let layout = Mono.layout cx.settled in
  (* The constructor's node stands between the datatype's and its payload's,
     and is no step of its own. *)
  let node =
    { here with inside = instance :: here.inside; level = here.level + 1 }
  in
  let constructor number (name, payload) =
    count_node cx node;
    let inner = below node (Payload name) in
    (match Layout.placement layout instance number with
    | Object_built when here.in_vector -> refuse inner Object_in_vector
    | Object_built | Image_singleton | In_slots -> ());
    match payload with
    | None -> (name, [])
    | Some payload -> (name, expand cx inner payload)
  in
  datatype_entries layout instance
    (List.mapi constructor (Mono.constructors cx.settled cx.span tycon args))

(* ---- The check ---- *)

let within_bounds slots table ~limit : figures =
  if slots > Codec.sendable_slots then raise (Refused (Too_many_slots slots));
  let { amount = objects; by } : Codec_figures.reached =
    Codec_figures.objects table
  in
  if objects > Codec.decoded_objects then
    raise (Refused (Too_many_objects { objects; by }));
  let { amount = words; by } : Codec_figures.reached =
    Codec_figures.words table ~limit
  in
  if words > Codec.table_slots then
    raise (Refused (Too_many_words { words; limit; by }));
  let smallest = Codec_figures.smallest table in
  if smallest > limit then raise (Refused (Beyond_limit { smallest; limit }));
  { slots; objects; words; smallest; largest = Codec_figures.largest table }

let derived cx ty ~limit =
  let whole = { steps = []; level = 1; inside = []; in_vector = false } in
  let table = expand cx whole ty in
  let slots = Layout.count (Mono.layout cx.settled) (leaves cx whole ty) in
  let figures = within_bounds slots table ~limit in
  { program = cx.settled; ty; span = cx.span; limit; table; figures }

(* A count is an [int], so no encoding is longer. *)
let largest_limit = Int32.to_int Int32.max_int

let check program at span ty ~limit : (t, error) result =
  if limit < 1 || limit > largest_limit then
    Internal_error.at span "a message limit that no app has";
  match derived { settled = program; at; span; nodes = 0 } ty ~limit with
  | message -> Ok message
  | exception Refused refusal -> Error { ty; span; refusal }

(* ---- Diagnostics ---- *)

let part_text : part -> string = function
  | Function -> "a function"
  | Ref -> "a ref"
  | Array -> "an array"
  | Bits -> "a bits value"
  | Mailbox -> "a mailbox, which only its own process receives from"
  | Device -> "a device, which only the process that holds it uses"
  | Region -> "a region"
  | Runtime_value name ->
      Printf.sprintf "a %s, which only the process that has it can use" name
  | Recursive name ->
      Printf.sprintf "a value of the recursive datatype %s" name
  | Object_in_vector ->
      Printf.sprintf
        "a vector whose element is an object, so its objects grow in number \
         with its length and a message has at most %d"
        Codec.decoded_objects
  | Empty_element -> "a vector whose elements hold nothing"
  | Too_wide_element words ->
      Printf.sprintf
        "a vector whose element takes %d words, and an element of a message \
         takes at most %d"
        words Codec.table_slots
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

(* What to send in place of a part, where one answer serves every program. *)
let instead_text : part -> string = function
  | Function ->
      "; send the data the function would be applied to or a constructor that \
       names what to do, and let the receiver apply its own function"
  | Ref -> "; send what the ref holds"
  | Mailbox -> "; send its address, which Process.self gives"
  | Device -> "; send what the receiver would do with it to the process that holds it"
  | Array -> "; send its elements as a vector"
  | Region ->
      "; send the value kept in the region, which is copied out of it"
  | Bits ->
      "; send its bits as a bytes value, padded to whole bytes, and their \
       number beside it"
  | Empty_element -> "; send its length as an int"
  | Runtime_value _ | Recursive _ | Object_in_vector
  | Too_wide_element _ | Too_many_nodes | Too_many_levels ->
      ""

let by_text = function
  | [] -> ""
  | by -> Printf.sprintf ", as a value built with %s does" (sequence by)

let reason_text : refusal -> string = function
  | Holds { part; place } ->
      Printf.sprintf "it holds %s%s%s" (part_text part) (place_text place)
        (instead_text part)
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

let describe ({ ty; span = _; refusal } : error) =
  Printf.sprintf "a value of type %s cannot be a message: %s"
    (String.concat "" (Types.describe [ ty ]))
    (reason_text refusal)
