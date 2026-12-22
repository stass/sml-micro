(** Place: where in the source a construct is that an instruction or the end
    of a block computes, and the calls it was entered by that the program
    makes no more.

    A call given a copy of its callee (Inlining) is not made: the copy's
    blocks stand in the function that holds the call.  A stop there has no
    frame for the call, so the place of each construct in the copy holds
    it. *)

(** A place: [span], the construct; [written_in], the function it is
    written in, which for a construct of a copy is the copy, named as its
    original, and not the function whose code holds the instruction, and
    for one of a [while] is the function that holds the loop; and
    [entered_at], where the construct is in a copy, the call the copy was
    entered by, with that call's own [entered_at].  A copy whose call was in
    tail position has the [entered_at] of its caller: the call made would
    have given up the caller's frame. *)
type t = private {
  span : Span.t;
  written_in : Core_name.func;
  entered_at : t option;
}

val v : Span.t -> written_in:Core_name.func -> entered_at:t option -> t

val span : t -> Span.t

(** [chain place]: [place], then the calls it was entered by, innermost
    first: every construct a stop at [place] names. *)
val chain : t -> t list

(** One construct in words, the calls it was entered by left out: its
    location as Span.describe writes it, and the function it is written
    in. *)
val describe : t -> string
