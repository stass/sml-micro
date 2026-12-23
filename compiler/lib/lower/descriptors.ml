(* Descriptors: the numbering of an app's message descriptors by content.
   Entry point: [number]; the sendable check (Sendable) makes its messages. *)

type descriptor = {
  table : Codec_table.t;
  figures : Sendable_types.figures;
  types : Types.t list;
  span : Span.t;
}

(* A table's identity.  [exact] alone tells tables apart; [content], which
   calls a datatype by its source name, comes first in the order, since an
   instance's number follows the order of the declarations. *)
type key = { content : string; exact : string }

module Key_map = Map.Make (struct
  type t = key

  let compare a b =
    match String.compare a.content b.content with
    | 0 -> String.compare a.exact b.exact
    | order -> order
end)

type t = { numbers : int Key_map.t; descriptors : descriptor list }

let key (message : Sendable.t) =
  {
    content = Codec_table.text ~name:Core_type.datatype_name message.table;
    exact = Codec_table.text ~name:Core_type.datatype_text message.table;
  }

let of_one_app ~limit (messages : Sendable.t list) =
  match messages with
  | [] -> ()
  | first :: _ ->
      List.iter
        (fun (message : Sendable.t) ->
          if message.program != first.program || message.limit <> limit
          then
            Internal_error.at message.span
              "message types of two programs, or under another limit, numbered together")
        messages

let add found (message : Sendable.t) =
  Key_map.update (key message)
    (function
      | Some descriptor ->
          Some { descriptor with types = message.ty :: descriptor.types }
      | None ->
          let { table; figures; ty; span; _ } : Sendable.t = message in
          Some { table; figures; types = [ ty ]; span })
    found

let number ~limit messages =
  of_one_app ~limit messages;
  let found = List.fold_left add Key_map.empty messages in
  let in_order_given descriptor =
    { descriptor with types = List.rev descriptor.types }
  in
  {
    numbers =
      Key_map.of_list
        (List.mapi (fun number (key, _) -> (key, number))
           (Key_map.bindings found));
    descriptors =
      List.map
        (fun (_, descriptor) -> in_order_given descriptor)
        (Key_map.bindings found);
  }

let descriptors t = t.descriptors

let number_of t (message : Sendable.t) =
  match Key_map.find_opt (key message) t.numbers with
  | Some number -> number
  | None ->
      Internal_error.at message.span "a message type that was not numbered"
