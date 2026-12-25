(* The rainbow on a color LED: one turn of the color wheel, a place at each tick of a
   timer, and the LED off at its end.  An index past the strip is refused. *)

datatype msg = Tick

fun turn (led, self : msg Process.mailbox, hue) =
  case Process.receive self of
    Tick =>
      ( ColorLed.set (led, 0, Color.dim (Color.wheel hue, 77))
      ; ColorLed.show led
      ; if hue = 255 then () else turn (led, self, hue + 1) )

fun main ({led : ColorLed.strip}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; turn (led, self, 0)
  ; case ColorLed.set (led, ColorLed.length led, 0w0) of
      Err ColorLed.Set.Range => ()
    | _ => General.unreachable ()
  ; ignore (ColorLed.set (led, 0, 0w0))
  ; ignore (ColorLed.show led) )
