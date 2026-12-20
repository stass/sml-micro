(* Value_var: binder identities, numbered from a supply in the order the
   walk meets the binders, so the numbering is deterministic.  Entry
   points: [supply], [fresh], and [as_specified] for a sealed
   binder.  Callers: Infer, and the stages that read the
   typed tree. *)

type t = {
  id : int;
  name : string;
  span : Span.t;
  specification : Types.t option;
}

type supply = { mutable next_id : int }

let supply () = { next_id = 0 }

let fresh supply name span =
  let id = supply.next_id in
  supply.next_id <- id + 1;
  { id; name; span; specification = None }

let as_specified binder ~specification =
  { binder with specification = Some specification }

let specified binder = Option.is_some binder.specification

let specification binder = binder.specification

let equal a b = Int.equal a.id b.id

let compare a b = Int.compare a.id b.id

let name binder = binder.name

let span binder = binder.span
