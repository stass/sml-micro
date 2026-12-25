(* A process that takes a number of ticks of a repeating timer and returns, for
   the figures of a port's idle: how late a tick is, and how long the core
   sleeps between two. *)

datatype msg = Tick

fun take (_, 0) = ()
  | take (self : msg Process.mailbox, left) =
      case Process.receive self of
        Tick => take (self, left - 1)

fun ticks (self, period, count) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds period, Tick))
  ; take (self, count) )

fun every1 ((), self) = ticks (self, 1, 1000)

fun every20 ((), self) = ticks (self, 20, 100)
