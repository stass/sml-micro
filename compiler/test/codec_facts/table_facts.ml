(* Table_facts: a codec table as spec/codec's rows.  The table is written as
   it stands: a fact it lacks is a row the specification misses, and nothing
   here works out what a decode should write.  Entry point: [app]. *)

let descriptor app number = Printf.sprintf "%s_d%d" app number

(* The names of an image's shapes, each with what it describes, latest
   first, and the lines written so far. *)
type cx = {
  app : string;
  out : Buffer.t;
  mutable shapes : (Layout.subject * string) list;
  mutable singletons : string list;
}

let fact cx format = Printf.bprintf cx.out (format ^^ ".\n")

let same_subject (a : Layout.subject) (b : Layout.subject) =
  match (a, b) with
  | Constructor (x, m), Constructor (y, n) ->
      Core_type.same_datatype x y && m = n
  | Object x, Object y -> Core_type.equal x y
  | Closure x, Closure y -> Core_name.compare_func x y = 0
  | (Constructor _ | Object _ | Closure _), _ -> false

(* The name of the shape of [subject], stated by [state] at its first use. *)
let shape cx subject state =
  let is_known (known, _) = same_subject known subject in
  match List.find_opt is_known cx.shapes with
  | Some (_, name) -> name
  | None ->
      let name = Printf.sprintf "%s_h%d" cx.app (List.length cx.shapes) in
      cx.shapes <- (subject, name) :: cx.shapes;
      state name;
      name

let letters words =
  let letter : Layout.word -> string = function
    | Scalar -> "s"
    | Reference -> "r"
    | Nullable_reference -> "n"
  in
  String.concat "" (List.map letter words)

(* What a shape says of its words: a reference is one bit of a bitmap,
   whether or not it may be null. *)
let bitmap words = String.map (function 'n' -> 'r' | c -> c) (letters words)

let constructor_shape cx datatype number payload =
  shape cx
    (Constructor (datatype, number))
    (fun name ->
      fact cx
        "shape(id: :%s, kind: :constructor, tag: %d, payload: \"%s\")"
        name number (bitmap payload))

let vector_shape cx ({ elements; description; _ } : Codec_table.vector) =
  shape cx
    (Object (Vector elements))
    (fun name ->
      let width, kinds =
        match description with
        | Packed width -> (Layout.packed_bytes width, "")
        | Run words -> (0, bitmap words)
      in
      fact cx "array_shape(id: :%s, kind: :vector, width: %d, kinds: \"%s\")"
        name width kinds)

let singleton cx shape =
  let name = shape ^ "_only" in
  if not (List.mem name cx.singletons) then (
    cx.singletons <- name :: cx.singletons;
    fact cx "image_object(id: :%s, shape: :%s)" name shape);
  name

let rec run cx name entries =
  List.iteri
    (fun ord entry ->
      let id = Printf.sprintf "%s_%d" name ord in
      let row kind =
        fact cx "entry(id: :%s, run: :%s, ord: %d, type: :%s)" id name ord kind
      in
      match (entry : Codec_table.entry) with
      | Fixed leaf | Byte_string leaf -> row (Codec.leaf_info leaf).id
      | Vector vector ->
          row (Codec.leaf_info Vector).id;
          fact cx "vector_shape(entry: :%s, shape: :%s)" id
            (vector_shape cx vector);
          let element = id ^ "_e" in
          fact cx "element_run(entry: :%s, run: :%s)" id element;
          ended_run cx element vector.element_run ~leaves:"element"
      | Datatype datatype ->
          row "datatype";
          datatype_entry cx id datatype)
    entries

and ended_run cx name entries ~leaves =
  fact cx "end_mark(run: :%s, leaves: :%s)" name leaves;
  run cx name entries

and datatype_entry cx id { representation; layout; alternatives } =
  let repr =
    match representation with
    | Flat -> "flat"
    | Nullable -> "nullable"
    | Boxed _ -> "boxed"
  in
  fact cx "datatype_entry(entry: :%s, repr: :%s, ctors: %d, layout: \"%s\")" id
    repr
    (List.length alternatives)
    (letters layout);
  List.iteri
    (fun number ({ constructor = _; action } : Codec_table.alternative) ->
      alternative cx id representation number action)
    alternatives

and alternative cx id representation number (action : Codec_table.action) =
  let row unused =
    fact cx "alternative(entry: :%s, ctor: %d, unused: %d)" id number unused
  in
  let shape payload =
    match (representation : Codec_table.representation) with
    | Boxed datatype -> constructor_shape cx datatype number payload
    | Flat | Nullable -> failwith "an object of a datatype that is not boxed"
  in
  let payload_run entries ~leaves =
    let name = Printf.sprintf "%s_c%d" id number in
    fact cx "run_of(entry: :%s, ctor: %d, run: :%s)" id number name;
    ended_run cx name entries ~leaves
  in
  match action with
  | Null ->
      row 0;
      fact cx "null_alternative(entry: :%s, ctor: %d)" id number
  | Singleton ->
      row 0;
      fact cx "singleton(entry: :%s, ctor: %d, object: :%s)" id number
        (singleton cx (shape []))
  | In_place { run = []; unused } -> row unused
  | In_place { run = _ :: _ as entries; unused } ->
      row unused;
      payload_run entries ~leaves:"inline"
  | Box { payload; run = entries } ->
      row 0;
      fact cx "box(entry: :%s, ctor: %d, shape: :%s)" id number (shape payload);
      payload_run entries ~leaves:"object"

let described cx number ({ table; figures; _ } : Descriptors.descriptor) =
  let id = descriptor cx.app number in
  fact cx "descriptor(id: :%s, app: :%s, root: :%s_r, slots: %d)" id cx.app id
    figures.slots;
  fact cx
    "figures(descriptor: :%s, objects: %d, words: %d, smallest: %d, \
     largest: %d)"
    id figures.objects figures.words figures.smallest figures.largest;
  run cx (id ^ "_r") table

let app name ~limit descriptors =
  let cx =
    { app = name; out = Buffer.create 4096; shapes = []; singletons = [] }
  in
  fact cx "app(id: :%s, limit: %d)" name limit;
  List.iteri (described cx) (Descriptors.descriptors descriptors);
  Buffer.contents cx.out
