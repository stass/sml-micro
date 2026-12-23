(* The message descriptors of a program as text, an entry a line, what a run
   holds indented below its owner. *)

let slots words =
  String.concat ""
    (List.map
       (function
         | Layout.Scalar -> "s" | Reference -> "r" | Nullable_reference -> "n")
       words)

let plural count noun = Printf.sprintf "%d %s%s" count noun (if count = 1 then "" else "s")

let line buffer ~depth format =
  Buffer.add_string buffer (String.make (2 * depth) ' ');
  Printf.bprintf buffer (format ^^ "\n")

let rec run shapes buffer ~depth entries =
  List.iter (entry shapes buffer ~depth) entries

and entry shapes buffer ~depth : Codec_table.entry -> unit = function
  | Fixed leaf | Byte_string leaf -> line buffer ~depth "%s" (Codec.leaf_info leaf).id
  | Vector { elements; element_run; description = _ } ->
      line buffer ~depth "vector, shape %d"
        (Layout.shape_id shapes (Object (Vector elements)));
      run shapes buffer ~depth:(depth + 1) element_run
  | Datatype { representation; layout; alternatives } ->
      let name =
        match representation with
        | Flat -> "flat datatype"
        | Nullable -> "nullable datatype"
        | Boxed datatype -> "boxed datatype " ^ Core_type.datatype_name datatype
      in
      line buffer ~depth "%s, slots %s, %s" name (slots layout)
        (plural (List.length alternatives) "constructor");
      List.iteri
        (alternative shapes buffer ~depth:(depth + 1) representation)
        alternatives

and alternative shapes buffer ~depth representation number
    ({ constructor; action } : Codec_table.alternative) =
  let line format = line buffer ~depth ("%d %s: " ^^ format) number constructor in
  let shape () =
    match (representation : Codec_table.representation) with
    | Boxed datatype -> Layout.shape_id shapes (Constructor (datatype, number))
    | Flat | Nullable ->
        Internal_error.unlocated "an object of a datatype that is not boxed"
  in
  let inside = run shapes buffer ~depth:(depth + 1) in
  match action with
  | Null -> line "null"
  | Singleton -> line "singleton, shape %d" (shape ())
  | In_place { run; unused } ->
      line "in place, %s unused" (plural unused "slot");
      inside run
  | Box { run; payload = _ } ->
      line "object, shape %d" (shape ());
      inside run

let descriptor shapes buffer number
    ({ table; figures; types; span = _ } : Descriptors.descriptor) =
  let ({ slots; objects; words; smallest; largest } : Sendable_types.figures) = figures in
  Printf.bprintf buffer "descriptor %d %s: %s, %s, %s, %d to %d bytes\n" number
    (String.concat " = "
       (List.map (fun ty -> String.concat "" (Types.describe [ ty ])) types))
    (plural slots "slot") (plural objects "object") (plural words "word") smallest
    largest;
  run shapes buffer ~depth:1 table

let text ~message_limit shapes descriptors =
  let buffer = Buffer.create 256 in
  Printf.bprintf buffer "message limit %s\n" (plural message_limit "byte");
  (match Descriptors.descriptors descriptors with
  | [] -> ()
  | listed ->
      Buffer.add_string buffer "message descriptors\n";
      List.iteri (descriptor shapes buffer) listed);
  Buffer.contents buffer
