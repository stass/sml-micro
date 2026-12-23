type role = Allocates of int | Receives of int | Receives_by of int | Ends | Passes

(* An allocation's place in its group: the first, which the group's
   RESERVE precedes, or a later one. *)
type share = Opens of int | Joins of int | Outside

(* The group open at an instruction: its words, and whether the receive that
   opened it gives up at a deadline. *)
type group = { words : int; gives_up : bool }

let fits ~limit { words = held; gives_up = _ } words = held + words <= limit

(* An instruction's share of the group open before it, and the group open
   after it: the one rule of where a group opens, joins and ends. *)
let share ~span ~limit group role =
  let opens ~gives_up words = (Opens words, Some { words; gives_up }) in
  match role with
  | (Allocates words | Receives words | Receives_by words) when words > limit ->
      Internal_error.at span
        (Printf.sprintf "emission met an allocation of %d words, over the %d one RESERVE states"
           words limit)
  | Allocates words -> (
      match group with
      | Some open_ when fits ~limit open_ words ->
          (Joins words, Some { open_ with words = open_.words + words })
      | Some _ | None -> opens ~gives_up:false words)
  | Receives words -> opens ~gives_up:false words
  | Receives_by words -> opens ~gives_up:true words
  | Ends -> (Outside, None)
  | Passes -> (Outside, group)

(* Each instruction's share, in reverse, and the group open at the end. *)
let shares ~span ~limit roles =
  let step (shares, group) role =
    let share, group = share ~span ~limit group role in
    (share :: shares, group)
  in
  List.fold_left step ([], None) roles

(* Backward, each group's count: [later] is the words of the allocations
   after the current one that join the same group. *)
let count (later, counts) share =
  match share with
  | Opens words -> (0, Some (words + later) :: counts)
  | Joins words -> (later + words, None :: counts)
  | Outside -> (later, None :: counts)

(* The words that the first of [next] takes from [group], the one open at the end
   of the block before. *)
let crossing ~limit group next =
  match (group, next) with
  | Some ({ gives_up = true; _ } as open_), Allocates words :: _ when fits ~limit open_ words ->
      Some words
  | (Some _ | None), ([] | (Allocates _ | Receives _ | Receives_by _ | Ends | Passes) :: _) -> None

let counts ~span ~limit ~before roles ~after =
  let own roles =
    let shares, group = shares ~span ~limit roles in
    let later = Option.value (crossing ~limit group after) ~default:0 in
    snd (List.fold_left count (later, []) shares)
  in
  match (crossing ~limit (snd (shares ~span ~limit before)) roles, roles) with
  | Some _, _ :: rest -> None :: own rest
  | Some _, [] | None, _ -> own roles
