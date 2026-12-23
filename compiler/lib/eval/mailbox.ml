(* The contract is in the interface. *)

module Slots = Map.Make (Int)

type token = int

type registration = {
  bytes : string;
  period : Logical_time.ticks option;
  due : Logical_time.ticks option;  (** [None] once a timer that fires once has *)
  firings : int;  (** those that no delivery has taken *)
}

(* [last] is the token of the slot's last registration, and the slot's number
   before the first: a word of generation zero, which names none. *)
type slot = { last : token; held : registration option }

(* A message that a peer sent, or a slot's marker. *)
type record = Sent of string | Marker of int
type t = { slots : slot Slots.t; ring : record list }

let empty ~registrations =
  {
    slots = Slots.of_seq (Seq.init registrations (fun slot -> (slot, { last = slot; held = None })));
    ring = [];
  }

(* ---- Tokens ---- *)

let token_bits = 32

(* The least power of two that is no less than the slots. *)
let stride registrations =
  let rec from power = if power >= registrations then power else from (2 * power) in
  from 1

let next_token ~registrations ~bits token =
  let stride = stride registrations in
  let next = (token + stride) mod (1 lsl bits) in
  if next < stride then next + stride else next

(* The slot and the registration that [token] names. *)
let named { slots; _ } token =
  match Slots.min_binding_opt (Slots.filter (fun _ { last; _ } -> last = token) slots) with
  | Some (slot, { held = Some registration; _ }) -> Some (slot, registration)
  | Some (_, { held = None; _ }) | None -> None

let with_held mailbox slot held =
  let change = Option.map (fun (slot : slot) -> { slot with held }) in
  { mailbox with slots = Slots.update slot change mailbox.slots }

(* ---- Registrations ---- *)

let free mailbox = Slots.filter (fun _ { held; _ } -> Option.is_none held) mailbox.slots
let has_free_slot mailbox = not (Slots.is_empty (free mailbox))
let send mailbox bytes = { mailbox with ring = mailbox.ring @ [ Sent bytes ] }

let register mailbox ~due ~period bytes =
  match Slots.min_binding_opt (free mailbox) with
  | None -> None
  | Some (slot, { last; _ }) ->
      let registrations = Slots.cardinal mailbox.slots in
      let token = next_token ~registrations ~bits:token_bits last in
      let held = Some { bytes; period; due = Some due; firings = 0 } in
      Some (token, { mailbox with slots = Slots.add slot { last = token; held } mailbox.slots })

let cancel mailbox token =
  match named mailbox token with
  | None -> mailbox
  | Some (slot, _) -> with_held mailbox slot None

(* ---- Firings ---- *)

let is_due ~clock { due; _ } =
  match due with Some due -> due <= clock | None -> false

(* A pending registration has its marker in the ring, and the marker that one
   before it left is taken over where it stands, so a firing appends a marker
   only where the slot has none. *)
let marked ring slot = if List.mem (Marker slot) ring then ring else ring @ [ Marker slot ]

let serve mailbox ~clock token =
  match named mailbox token with
  | Some (slot, ({ due = Some due; _ } as registration)) when due <= clock ->
      let count, due =
        match registration.period with
        | None -> (1, None)
        | Some period ->
            let count, next = Logical_time.late ~clock ~due ~period in
            (count, Some next)
      in
      let firings = Logical_time.pending ~held:registration.firings ~more:count in
      let mailbox = with_held mailbox slot (Some { registration with due; firings }) in
      Some (count, { mailbox with ring = marked mailbox.ring slot })
  | Some _ | None -> None

let held { slots; _ } =
  List.filter_map
    (fun (_, { last; held }) -> Option.map (fun registration -> (last, registration)) held)
    (Slots.bindings slots)

let first_due mailbox =
  let earlier found (_, { due; _ }) =
    match (found, due) with
    | Some a, Some b -> Some (min a b)
    | None, time | time, None -> time
  in
  match List.fold_left earlier None (held mailbox) with
  | Some due when due < Logical_time.time_end -> Some due
  | Some _ | None -> None

let due mailbox ~clock =
  List.filter_map
    (fun (token, registration) -> if is_due ~clock registration then Some token else None)
    (held mailbox)

(* ---- Receiving ---- *)

type item =
  | Message of string
  | Firing of { token : token; missed : int; bytes : string }

(* The registration that a marker of [slot] delivers, if it has a firing that no
   delivery has taken; the marker is dead otherwise. *)
let pending { slots; _ } slot =
  match Slots.find_opt slot slots with
  | Some { last; held = Some ({ firings; _ } as registration) } when firings > 0 ->
      Some (last, registration)
  | Some _ | None -> None

type head =
  | Empty
  | Dead_marker of t
  | Item of item * t

let head mailbox =
  match mailbox.ring with
  | [] -> Empty
  | Sent bytes :: ring -> Item (Message bytes, { mailbox with ring })
  | Marker slot :: ring -> (
      let mailbox = { mailbox with ring } in
      match pending mailbox slot with
      | None -> Dead_marker mailbox
      | Some (token, registration) ->
          let { bytes; period; firings; _ } = registration in
          let missed = Logical_time.missed ~count:firings in
          let left = Option.map (fun _ -> { registration with firings = 0 }) period in
          Item (Firing { token; missed; bytes }, with_held mailbox slot left))

(* ---- Text ---- *)

let describe { slots; ring } =
  let record = function Sent bytes -> bytes | Marker slot -> "M" ^ string_of_int slot in
  let slot (_, { held; _ }) =
    match held with
    | None -> "free"
    | Some { firings = 0; _ } -> "waits"
    | Some { firings; _ } -> string_of_int firings
  in
  String.concat " "
    (("[" ^ String.concat "," (List.map record ring) ^ "]") :: List.map slot (Slots.bindings slots))
