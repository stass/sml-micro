(** Shortest_derivation: which facts follow from the ones a problem starts
    with, each with a cheapest reason. *)

(** Why a fact holds, with what that derivation costs, or [highest_cost]
    where that is less. *)
type 'reason settled = { cost : int; reason : 'reason }

(** A derivation of [fact]. *)
type 'reason derived = { fact : int; cost : int; reason : 'reason }

(** Costs above it count as it.  A reason can be a chain of two others, so a
    cost can double with each fact, past every integer. *)
val highest_cost : int

(** [settle ~facts ~given ~consequences]: the settled facts among
    0 to [facts - 1], by number, and the number of derivations taken.
    [given] are the derivations that need no other fact.  As each fact is
    settled, [consequences ~settled fact cost] are the derivations that use
    [fact] and otherwise only facts that [settled] gives; a consequence costs
    no less than the facts it uses.  So facts settle in the order of their
    least cost, each with a reason of that cost, whose own facts were settled
    before it: following reasons ends.  Among derivations that cost the same,
    the one taken first stays, so the same problem gives the same reasons. *)
val settle :
  facts:int ->
  given:'reason derived list ->
  consequences:
    (settled:(int -> 'reason settled option) -> int -> int -> 'reason derived list) ->
  'reason settled option array * int
