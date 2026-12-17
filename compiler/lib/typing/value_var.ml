(* Value_var: binder identities, numbered from a supply in the order the
   walk meets the binders, so the numbering is deterministic.  Entry
   points: [supply], [fresh].  Callers: Infer, and the stages that read the
   typed tree. *)

type t = { id : int; name : string; span : Span.t }

type supply = { mutable next_id : int }

let supply () = { next_id = 0 }

let fresh supply name span =
  let id = supply.next_id in
  supply.next_id <- id + 1;
  { id; name; span }

let equal a b = Int.equal a.id b.id

let compare a b = Int.compare a.id b.id

let name binder = binder.name

let span binder = binder.span
