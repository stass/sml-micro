type role = Allocates of int | Receives of int | Ends | Passes

(* An allocation's place in its group: the first, which the group's
   RESERVE precedes, or a later one. *)
type share = Opens of int | Joins of int | Outside

(* Forward, each instruction's share: [open_words] is the words of the
   group open before it, if any. *)
let rec shares ~span ~limit open_words = function
  | [] -> []
  | role :: roles ->
      let share, open_words =
        match role with
        | (Allocates words | Receives words) when words > limit ->
            Internal_error.at span
              (Printf.sprintf
                 "emission met an allocation of %d words, over the %d one RESERVE states" words
                 limit)
        | Allocates words -> (
            match open_words with
            | Some total when total + words <= limit -> (Joins words, Some (total + words))
            | Some _ | None -> (Opens words, Some words))
        | Receives words -> (Opens words, Some words)
        | Ends -> (Outside, None)
        | Passes -> (Outside, open_words)
      in
      share :: shares ~span ~limit open_words roles

(* Backward, each group's count: [later] is the words of the allocations
   after the current one that join the same group. *)
let count share (later, counts) =
  match share with
  | Opens words -> (0, Some (words + later) :: counts)
  | Joins words -> (later + words, None :: counts)
  | Outside -> (later, None :: counts)

let counts ~span ~limit roles =
  snd (List.fold_right count (shares ~span ~limit None roles) (0, []))
