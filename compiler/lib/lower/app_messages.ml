(* App_messages: see app_messages.mli.  One type is checked once, whatever
   number of operations send it, and its answer is the answer for each. *)

module Type_map = Map.Make (Closed_type)

type t = {
  settled : Mono.t;
  checked : Sendable.t Type_map.t;
  descriptors : Descriptors.t;
}

type refusal = { error : Sendable.error; path : Mono.step list }

let check settled ~limit =
  let add (answers, refusals) (message : Mono.message) =
    let answer =
      match Type_map.find_opt message.sent answers with
      | Some answer -> answer
      | None ->
          Sendable.check settled message.sent_at message.operation
            (Closed_type.ty message.sent)
            ~limit
    in
    let refusals =
      match answer with
      | Ok _ -> refusals
      | Error error ->
          { error = { error with span = message.operation };
            path = Mono.path_to_message message }
          :: refusals
    in
    (Type_map.add message.sent answer answers, refusals)
  in
  match List.fold_left add (Type_map.empty, []) (Mono.messages settled) with
  | answers, [] ->
      let checked = Type_map.filter_map (fun _ -> Result.to_option) answers in
      let sendable = List.map snd (Type_map.bindings checked) in
      Ok { settled; checked; descriptors = Descriptors.number ~limit sendable }
  | _, (_ :: _ as refusals) -> Error (List.rev refusals)

let describe { error; path } = Mono.with_path (Sendable.describe error) path
let descriptors t = t.descriptors

let descriptor_at t place span ty =
  match Type_map.find_opt (Mono.closed_at t.settled place span ty) t.checked with
  | Some message -> Descriptors.number_of t.descriptors message
  | None -> Internal_error.at span "a message type the settling did not meet"
