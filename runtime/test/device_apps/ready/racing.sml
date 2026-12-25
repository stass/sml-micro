(* A color LED whose frames follow each other as fast as the wire takes them, beside
   a process that never waits.  The parts of every color that is shown add up to 85,
   so a frame of two colors shows. *)

datatype msg = Never

fun color (red, green, blue) =
  U32.orb (U32.shiftLeft (U32.fromInt red, 0w16),
    U32.orb (U32.shiftLeft (U32.fromInt green, 0w8), U32.fromInt blue))

fun wheel hue =
  if hue < 85 then color (85 - hue, hue, 0)
  else if hue < 170 then color (0, 170 - hue, hue - 85)
  else color (hue - 170, 0, 255 - hue)

(* What is refused while a frame is out is asked again, and never waited for. *)
fun race (led, hue) =
  case ColorLed.set (led, ColorLed.length led - 1, wheel hue) of
    Ok () => (ignore (ColorLed.show led); race (led, (hue + 1) mod 256))
  | Err _ => race (led, (hue + 1) mod 256)

fun main ({led : ColorLed.strip}, _ : msg Process.mailbox) : unit = race (led, 0)

fun spin n = spin (if n = 0 then 1000 else n - 1)

fun spinner ((), _ : msg Process.mailbox) : unit = spin 0
