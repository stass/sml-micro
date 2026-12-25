(* A pin that changes at each tick of a timer, the first program of a device: it
   leaves the pin on for its end policy to change.  The other entries leave it off,
   and end by a fault. *)

datatype msg = Tick

fun blink (_, _, _, 0) = ()
  | blink (led, self : msg Process.mailbox, on, left) =
      case Process.receive self of
        Tick => (Pin.set (led, on); blink (led, self, not on, left - 1))

fun change (led, self, times) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; blink (led, self, true, times) )

fun main ({led : Pin.output}, self) = change (led, self, 5)

fun returnsOff ({led : Pin.output}, self) = change (led, self, 4)

fun faultsOn ({led : Pin.output}, self) : unit =
  (change (led, self, 5); General.unreachable ())

fun faultsOff ({led : Pin.output}, self) : unit =
  (change (led, self, 4); General.unreachable ())
