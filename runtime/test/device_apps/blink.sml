(* A pin that changes at each tick of a timer, the first program of a device: it
   leaves the pin on for its end policy to change. *)

datatype msg = Tick

fun blink (_, _, _, 0) = ()
  | blink (led, self : msg Process.mailbox, on, left) =
      case Process.receive self of
        Tick => (Pin.set (led, on); blink (led, self, not on, left - 1))

fun main ({led : Pin.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; blink (led, self, true, 5) )
