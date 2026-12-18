(* Layout_facts: the layouts of a program written as spec/layout's facts.

   Data flow.  Each instance gets its symbol from its position in
   Layout.declarations; every row is read from Layout's answers for that
   instance (its representation, each constructor's expansion and object
   words, its null constructor) and written in the specification's
   letters: [s] a scalar word, [r] a reference never null, [n] a
   nullable one.  Nothing here decides a layout; the bitmap and the byte
   size of an object are spelled out from its words as "Object layout"
   states them. *)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

(* spec/layout's bounds object_header_words, word_bytes and bitmap_word_bits. *)
let object_header_words = 1

let word_bytes = 4

let bitmap_word_bits = 32

let letter : Layout.word -> char = function
  | Scalar -> 's'
  | Reference -> 'r'
  | Nullable_reference -> 'n'

let letters words = String.of_seq (Seq.map letter (List.to_seq words))

let is_reference : Layout.word -> bool = function
  | Scalar -> false
  | Reference | Nullable_reference -> true

(* The symbols of the instances, by position. *)
let names layout =
  List.fold_left
    (fun (names, index) (declaration : Core_ir.datatype_declaration) ->
      ( Datatype_map.add declaration.declared (Printf.sprintf "d%d" index) names,
        index + 1 ))
    (Datatype_map.empty, 0)
    (Layout.declarations layout)
  |> fst

let constructor_name name number = Printf.sprintf "%s_%d" name number

let leaf_name names (leaf : Core_type.leaf) =
  match leaf with
  | Datatype datatype -> Datatype_map.find datatype names
  | Integer _ | Float _ | Bool | Char -> Core_type.text leaf
  | Ref _ | Array _ | Vector _ ->
      Internal_error.unlocated
        "the layout facts state no object type (tracker \
         layout_dump_follows_spec_shapes)"

let declarations layout =
  let names = names layout in
  let buffer = Buffer.create 1024 in
  Buffer.add_string buffer "scalar(id: :bool).\n";
  List.iter
    (fun (declaration : Core_ir.datatype_declaration) ->
      let name = Datatype_map.find declaration.declared names in
      Printf.bprintf buffer "datatype(id: :%s) {\n" name;
      if declaration.exempt then Buffer.add_string buffer "  exempt().\n";
      List.iteri
        (fun number (constructor : Core_ir.constructor_declaration) ->
          Printf.bprintf buffer "  constructor(id: :%s, ord: %d) {"
            (constructor_name name number) number;
          List.iteri
            (fun ord leaf ->
              Printf.bprintf buffer " arg(ord: %d, type: :%s)." ord
                (leaf_name names leaf))
            constructor.payload_types;
          Buffer.add_string buffer " }\n")
        declaration.constructors;
      Buffer.add_string buffer "}\n")
    (Layout.declarations layout);
  Buffer.contents buffer

(* "Object layout": bit i mod 32 of bitmap word i div 32 is set where
   payload word i holds a reference; one bitmap word for each 32 payload
   words or part of them. *)
let bitmap words =
  let count = (List.length words + bitmap_word_bits - 1) / bitmap_word_bits in
  let bits = Array.make count 0 in
  List.iteri
    (fun index word ->
      if is_reference word then
        let k = index / bitmap_word_bits in
        bits.(k) <- bits.(k) lor (1 lsl (index mod bitmap_word_bits)))
    words;
  Array.to_list bits

(* A shape object: its payload words, its byte size with the header, and its
   bitmap words. *)
let box buffer ~shape words =
  let count = List.length words in
  Printf.bprintf buffer "box(shape: :%s, words: %d, bytes: %d).\n" shape count
    ((object_header_words + count) * word_bytes);
  List.iteri
    (fun index bits ->
      Printf.bprintf buffer "bitmap(shape: :%s, index: %d, bits: %d).\n" shape
        index bits)
    (bitmap words)

let repr_and_layout : Layout.representation -> string * (int * string) option =
  function
  | Enumeration -> ("scalar", Some (1, ""))
  | Nullable _ -> ("nullable", Some (0, "n"))
  | Flat { tagged; payload } ->
      ("flat", Some ((if tagged then 1 else 0), letters payload))
  | Boxed _ -> ("boxed", None)

(* Step 7's role of a constructor's number, where it is stored. *)
let role (representation : Layout.representation) ~null number =
  match representation with
  | Flat { tagged = true; _ } -> Some "tag"
  | Enumeration -> Some "value"
  | Boxed _ when null <> Some number -> Some "shape"
  | Boxed _ | Flat { tagged = false; _ } | Nullable _ -> None

let datatype_results buffer layout names (declaration : Core_ir.datatype_declaration)
    =
  let datatype = declaration.declared in
  let name = Datatype_map.find datatype names in
  let representation = Layout.representation layout datatype in
  let null = Layout.null_constructor layout datatype in
  let repr, laid_out = repr_and_layout representation in
  Printf.bprintf buffer "repr(datatype: :%s, representation: :%s).\n" name
    repr;
  Option.iter
    (fun (tag, kinds) ->
      Printf.bprintf buffer
        "layout(datatype: :%s, tag: %d, width: %d, kinds: \"%s\").\n" name tag
        (String.length kinds) kinds)
    laid_out;
  if
    not
      (List.exists is_reference (Layout.words layout (Core_type.Datatype datatype)))
  then Printf.bprintf buffer "scalar_only(type: :%s).\n" name;
  List.iteri
    (fun number _ ->
      let ctor = constructor_name name number in
      Printf.bprintf buffer "expansion(ctor: :%s, slots: \"%s\").\n" ctor
        (letters (Layout.expansion layout datatype number));
      Option.iter
        (fun role ->
          Printf.bprintf buffer
            "tag(ctor: :%s, datatype: :%s, value: %d, role: :%s).\n" ctor name
            number role)
        (role representation ~null number);
      if null = Some number then
        Printf.bprintf buffer "null_constructor(ctor: :%s, datatype: :%s).\n"
          ctor name;
      match representation with
      | Boxed _ when null <> Some number -> (
          (* A constructor names its shape; an image singleton is a header
             alone, a shape with no payload. *)
          match Layout.object_words layout datatype number with
          | None ->
              Printf.bprintf buffer "singleton(ctor: :%s).\n" ctor;
              box buffer ~shape:ctor []
          | Some words -> box buffer ~shape:ctor words)
      | Boxed _ | Enumeration | Nullable _ | Flat _ -> ())
    declaration.constructors

let results layout =
  let names = names layout in
  let buffer = Buffer.create 1024 in
  List.iter (datatype_results buffer layout names) (Layout.declarations layout);
  Buffer.contents buffer
