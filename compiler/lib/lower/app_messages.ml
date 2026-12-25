(* App_messages: see app_messages.mli.  One type is checked once, whatever
   number of operations send it, and its answer is the answer for each. *)

module Type_map = Map.Make (Closed_type)
module Type_set = Set.Make (Closed_type)

type t = {
  settled : Mono.t;
  checked : Sendable.t Type_map.t;
  descriptors : Descriptors.t;
}

type refusal = { error : Sendable.error; path : Mono.step list; met : Mono.met }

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
            path = Mono.path_to_message message;
            met = message.met }
          :: refusals
    in
    (Type_map.add message.sent answer answers, refusals)
  in
  let messages = Mono.messages settled in
  match List.fold_left add (Type_map.empty, []) messages with
  | answers, [] ->
      let operated =
        List.filter_map
          (fun (message : Mono.message) ->
            match message.met with
            | Operation | Registration | Watch _ -> Some message.sent
            | Mailbox _ -> None)
          messages
        |> Type_set.of_list
      in
      let checked =
        Type_map.filter_map
          (fun ty answer -> if Type_set.mem ty operated then Result.to_option answer else None)
          answers
      in
      let sendable = List.map snd (Type_map.bindings checked) in
      Ok { settled; checked; descriptors = Descriptors.number ~limit sendable }
  | _, (_ :: _ as refusals) -> Error (List.rev refusals)

type numbered = { number : int; figures : Sendable.figures }

let numbered t (message : Sendable.t) =
  { number = Descriptors.number_of t.descriptors message; figures = message.figures }

type mailbox =
  | No_mailbox
  | Never_used
  | Used of { message : numbered; registers : bool; watched : string list }

let mailbox t ~entry =
  let is_entry's (message : Mono.message) =
    match message.met with
    | Mailbox mailbox -> mailbox.entry = entry
    | Operation | Registration | Watch _ -> false
  in
  let messages = Mono.messages t.settled in
  match List.find_opt is_entry's messages with
  | None -> No_mailbox
  | Some { sent; _ } -> (
      match Type_map.find_opt sent t.checked with
      | None -> Never_used
      | Some message ->
          let met =
            List.filter_map
              (fun ({ sent = other; met; _ } : Mono.message) ->
                if Closed_type.compare other sent = 0 then Some met else None)
              messages
          in
          let kind : Mono.met -> string option = function
            | Watch { kind } -> kind
            | Operation | Registration | Mailbox _ -> None
          in
          let watched = List.sort_uniq String.compare (List.filter_map kind met) in
          Used { message = numbered t message; registers = List.mem Mono.Registration met; watched })

let describe { error; path; met = _ } = Mono.with_path (Sendable.describe error) path
let descriptors t = t.descriptors

let descriptor_at t place span ty =
  match Type_map.find_opt (Mono.closed_at t.settled place span ty) t.checked with
  | Some message -> numbered t message
  | None -> Internal_error.at span "a message type the settling did not meet"
