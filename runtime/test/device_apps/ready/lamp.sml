(* A lamp that blinks for as long as the board has power: the pin that the
   project file names changes ten times a second. *)

datatype msg = Tick

fun blink (led, self : msg Process.mailbox, on) =
  case Process.receive self of
    Tick => (Pin.set (led, on); blink (led, self, not on))

fun main ({led : Pin.output}, self) : unit =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 100, Tick))
  ; blink (led, self, true) )
