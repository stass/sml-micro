(* Place: a construct of the source and the calls it was entered by.
   Ssa_build makes each one, every pass after it carries it with the
   instruction or block it locates, and emission leaves it beside the
   instruction's PC.  Callers: the SSA passes, Slots, Emit, Listing. *)

type t = { span : Span.t; written_in : Core_name.func; entered_at : t option; reached_by : t option }

let v ?reached_by span ~written_in ~entered_at =
  { span; written_in; entered_at; reached_by = Option.value reached_by ~default:entered_at }

let span place = place.span

let rec chain place = place :: Option.fold ~none:[] ~some:chain place.entered_at

let rec reached place =
  place :: Option.fold ~none:[] ~some:reached place.reached_by

let describe place =
  Span.describe place.span ^ " in " ^ Core_name.func_name place.written_in
