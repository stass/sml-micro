(* Shortest_derivation: Dijkstra's algorithm over derivations, which may use
   more than one fact (Knuth's generalization): a derivation is offered once
   its last fact is settled, and waits in order of its cost, then of its
   arrival.

   Entry point: [settle]. *)

type 'reason settled = { cost : int; reason : 'reason }
type 'reason derived = { fact : int; cost : int; reason : 'reason }

(* A sum of a few costs stays far from the largest integer. *)
let highest_cost = 1 lsl 40

(* The derivations that wait, by cost and arrival. *)
module Waiting = Map.Make (struct
  type t = int * int

  let compare (cost, arrival) (cost', arrival') =
    match Int.compare cost cost' with 0 -> Int.compare arrival arrival' | order -> order
end)

let settle ~facts ~given ~consequences =
  let table = Array.make facts None and waiting = ref Waiting.empty and taken = ref 0 in
  let offer (derived : _ derived) =
    let cost = min derived.cost highest_cost in
    waiting := Waiting.add (cost, !taken) { derived with cost } !waiting;
    incr taken
  in
  let settled fact = table.(fact) in
  let rec next () =
    match Waiting.min_binding_opt !waiting with
    | None -> ()
    | Some (place, { fact; cost; reason }) ->
        waiting := Waiting.remove place !waiting;
        if Option.is_none table.(fact) then (
          table.(fact) <- Some { cost; reason };
          List.iter offer (consequences ~settled fact cost));
        next ()
  in
  List.iter offer given;
  next ();
  (table, !taken)
