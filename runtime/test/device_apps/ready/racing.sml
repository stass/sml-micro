(* A color LED whose frames follow each other as fast as the wire takes them, beside
   a process that never waits.  The parts of every color that is shown add up to 85,
   so a frame of two colors shows. *)

datatype msg = Never

(* What is refused while a frame is out is asked again, and never waited for. *)
fun race (led, hue) =
  case ColorLed.set (led, ColorLed.length led - 1, Color.dim (Color.wheel hue, 85)) of
    Ok () => (ignore (ColorLed.show led); race (led, (hue + 1) mod 256))
  | Err _ => race (led, (hue + 1) mod 256)

fun main ({led : ColorLed.strip}, _ : msg Process.mailbox) : unit = race (led, 0)

fun spin n = spin (if n = 0 then 1000 else n - 1)

fun spinner ((), _ : msg Process.mailbox) : unit = spin 0
