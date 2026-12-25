(* An LED that is on for a fiftieth of a second and off for as long, three times. *)

datatype msg = Tick

fun blink (_, _, _, 0) = ()
  | blink (led, self : msg Process.mailbox, on, left) =
      case Process.receive self of
        Tick => (Pin.set (led, on); blink (led, self, not on, left - 1))

fun main ({led : Pin.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 20, Tick))
  ; blink (led, self, true, 6) )
