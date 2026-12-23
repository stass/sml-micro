(* The codec tables of a program as the schema section states them. *)

(* The subjects a table names, in the order of its entries: a vector type, or
   a constructor whose value is its image singleton. *)
type named = Vector_type of Core_type.leaf | Singleton_of of Core_ir.constructor

let rec named_in run = List.concat_map named_by run

and named_by : Codec_table.entry -> named list = function
  | Fixed _ | Byte_string _ -> []
  | Vector { elements; element_run; description = _ } ->
      Vector_type (Vector elements) :: named_in element_run
  | Datatype { representation; alternatives; layout = _ } ->
      List.concat
        (List.mapi
           (fun index ({ action; constructor = _ } : Codec_table.alternative) ->
             match (action, representation) with
             | Singleton, Boxed datatype -> [ Singleton_of { datatype; index } ]
             | Singleton, (Flat | Nullable) ->
                 Internal_error.unlocated "a singleton of a datatype that is not boxed"
             | Null, _ -> []
             | (In_place { run; _ } | Box { run; _ }), _ -> named_in run)
           alternatives)

let named descriptors =
  List.concat_map
    (fun ({ table; span; _ } : Descriptors.descriptor) ->
      List.map (fun one -> (one, span)) (named_in table))
    (Descriptors.descriptors descriptors)

let vectors descriptors =
  List.filter_map
    (function Vector_type leaf, span -> Some (leaf, span) | Singleton_of _, _ -> None)
    (named descriptors)

let with_singletons descriptors objects =
  let add (known, added, next) = function
    | Vector_type _, _ -> (known, added, next)
    | Singleton_of constructor, _
      when List.exists (Constant_section.same_constructor constructor) known ->
        (known, added, next)
    | Singleton_of constructor, span ->
        let one : Core_ir.constant_object =
          {
            object_id = next;
            object_type = Datatype constructor.datatype;
            contents = Singleton constructor;
            span;
          }
        in
        (constructor :: known, one :: added, next + 1)
  in
  let known =
    List.filter_map
      (fun ({ contents; _ } : Core_ir.constant_object) ->
        match contents with
        | Singleton constructor -> Some constructor
        | Elements _ | Construction _ | Closure _ | Byte_string _ -> None)
      objects
  in
  let _, added, _ =
    List.fold_left add (known, [], List.length objects) (named descriptors)
  in
  objects @ List.rev added

let leaf : Codec.leaf -> Image.table_leaf = function
  | U8 -> U8
  | I8 -> I8
  | Char -> Char
  | U16 -> U16
  | I16 -> I16
  | U32 -> U32
  | I32 -> I32
  | U64 -> U64
  | I64 -> I64
  | F32 -> F32
  | Real -> Real
  | Pid -> Pid
  | Service -> Service
  | Reply_to -> Reply_to
  | Bytes -> Bytes
  | String -> String
  | Unit | Vector -> Internal_error.unlocated "a leaf that is no entry of one word"

let entries shapes constants descriptors =
  let shape_id = Layout.shape_id shapes in
  let rec run entries = List.map entry entries
  and entry : Codec_table.entry -> Schema_section.entry = function
    | Fixed one | Byte_string one -> Leaf (leaf one)
    | Vector { elements; element_run; description = _ } ->
        Vector { shape = shape_id (Object (Vector elements)); element = run element_run }
    | Datatype { representation; layout; alternatives } -> (
        let actions =
          List.map (fun ({ action; _ } : Codec_table.alternative) -> action) alternatives
        in
        match representation with
        | Flat ->
            Datatype
              (Flat
                 {
                   slots = List.length layout;
                   layout = Layout.bitmap layout;
                   alternatives = List.map in_place actions;
                 })
        | Nullable -> Datatype (Nullable (List.map null_or_payload actions))
        | Boxed datatype -> Datatype (Boxed (List.mapi (boxed datatype) actions)))
  and in_place : Codec_table.action -> Schema_section.in_place = function
    | In_place { run = []; unused } -> Empty { unused }
    | In_place { run = _ :: _ as entries; unused } -> Run { run = run entries; unused }
    | Null | Singleton | Box _ -> Internal_error.unlocated "a reference in place of a tag"
  and null_or_payload : Codec_table.action -> Schema_section.alternative_or_null = function
    | Null -> Null
    | In_place { run = _ :: _ as entries; unused = 0 } -> Payload (run entries)
    | In_place _ | Singleton | Box _ ->
        Internal_error.unlocated "a nullable datatype of more than its reference"
  and boxed datatype index : Codec_table.action -> Schema_section.boxed = function
    | Null -> Null_reference
    | Singleton ->
        let offset = Constant_section.singleton constants { datatype; index } in
        Singleton { word = offset / Image.word_bytes }
    | Box { run = entries; payload = _ } ->
        Object { shape = shape_id (Constructor (datatype, index)); run = run entries }
    | In_place _ -> Internal_error.unlocated "a boxed datatype with a payload in place"
  in
  List.map
    (fun ({ table; figures; _ } : Descriptors.descriptor) : Schema_section.descriptor ->
      let ({ slots; objects; words; smallest; largest } : Sendable_types.figures) = figures in
      { slots; objects; words; smallest; largest; table = run table })
    (Descriptors.descriptors descriptors)
