(* The rainbow on the color LED that the project file names: the hue moves by one
   place of 256 at each tick, so a turn takes five seconds.  A color has red, green
   and blue in its low bytes, here a third of the light that the LED can give. *)

datatype msg = Tick

fun color (red, green, blue) =
  U32.orb (U32.shiftLeft (U32.fromInt red, 0w16),
    U32.orb (U32.shiftLeft (U32.fromInt green, 0w8), U32.fromInt blue))

fun wheel hue =
  if hue < 85 then color (85 - hue, hue, 0)
  else if hue < 170 then color (0, 170 - hue, hue - 85)
  else color (hue - 170, 0, 255 - hue)

fun turn (led, self : msg Process.mailbox, hue) =
  case Process.receive self of
    Tick =>
      ( ignore (ColorLed.set (led, 0, wheel hue))
      ; ignore (ColorLed.show led)
      ; turn (led, self, (hue + 1) mod 256) )

fun main ({led : ColorLed.strip}, self) : unit =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 20, Tick))
  ; turn (led, self, 0) )
