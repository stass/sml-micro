(* Programs that leave the core no rest, for the figures of what runs above an
   engine: one process that computes and never waits, and beside it, in the
   second program, one that waits for each tick of a millisecond's timer. *)

datatype msg = Tick

fun spin (seed : word) : unit = spin (seed * 0w1664525 + 0w1013904223)

fun compute ((), _ : msg Process.mailbox) = spin 0w1

fun turns (self : msg Process.mailbox) =
  case Process.receive self of
    Tick => turns self

fun wait ((), self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; turns self )
