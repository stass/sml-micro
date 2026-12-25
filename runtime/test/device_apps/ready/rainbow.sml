(* The rainbow on the color LED that the project file names: the hue moves by one
   place of 256 at each tick, so a turn takes five seconds.  The LED gives
   a third of the light that it can. *)

datatype msg = Tick

fun turn (led, self : msg Process.mailbox, hue) =
  case Process.receive self of
    Tick =>
      ( ColorLed.set (led, 0, Color.dim (Color.wheel hue, 85))
      ; ColorLed.show led
      ; turn (led, self, (hue + 1) mod 256) )

fun main ({led : ColorLed.strip}, self) : unit =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 20, Tick))
  ; turn (led, self, 0) )
