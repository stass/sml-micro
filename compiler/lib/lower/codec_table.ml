(* Codec_table: the codec table of a message type.  Sendable makes it,
   Codec_figures reads its figures and Descriptors numbers it by its text. *)

type representation = Flat | Nullable | Boxed of Core_type.datatype

type entry =
  | Fixed of Codec.leaf
  | Byte_string of Codec.leaf
  | Vector of vector
  | Datatype of datatype

and vector = {
  elements : Core_type.leaf list;
  description : Layout.element;
  element_run : entry list;
}

and datatype = {
  representation : representation;
  layout : Layout.word list;
  alternatives : alternative list;
}

and alternative = { constructor : string; action : action }

and action =
  | Null
  | Singleton
  | In_place of { run : entry list; unused : int }
  | Box of { payload : Layout.word list; run : entry list }

type t = entry list

let tag_bytes count =
  let rec from bytes =
    if 1 lsl (8 * bytes) >= count then bytes else from (bytes + 1)
  in
  from 0

(* ---- The text ----

   A name stands between spaces, brackets or parentheses, none of which a
   name holds, so no two contents have one text.  An element's description
   follows from its leaves, and the payload of a box from its datatype and
   number, so the text holds neither. *)

let word_text : Layout.word -> string = function
  | Scalar -> "s"
  | Reference -> "r"
  | Nullable_reference -> "n"

let representation_text name = function
  | Flat -> "flat"
  | Nullable -> "nullable"
  | Boxed datatype -> "boxed " ^ name datatype

let element_leaf_text name : Core_type.leaf -> string = function
  | Datatype datatype -> name datatype
  | ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
    | Function _ ) as leaf ->
      Core_type.text leaf

let rec text ~name run =
  String.concat "" (List.map (fun entry -> entry_text ~name entry ^ ";") run)

and entry_text ~name = function
  | Fixed leaf | Byte_string leaf -> (Codec.leaf_info leaf).id
  | Vector { elements; description = _; element_run } ->
      Printf.sprintf "vector [%s](%s)"
        (String.concat " " (List.map (element_leaf_text name) elements))
        (text ~name element_run)
  | Datatype { representation; layout; alternatives } ->
      Printf.sprintf "%s %s[%s]"
        (representation_text name representation)
        (String.concat "" (List.map word_text layout))
        (String.concat "" (List.map (alternative_text ~name) alternatives))

and alternative_text ~name { constructor = _; action } =
  match action with
  | Null -> "(null)"
  | Singleton -> "(singleton)"
  | In_place { run; unused } ->
      Printf.sprintf "(%s %d)" (text ~name run) unused
  | Box { payload = _; run } -> Printf.sprintf "(box %s)" (text ~name run)
