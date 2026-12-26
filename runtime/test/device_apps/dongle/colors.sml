(* A light of three colors fades from each color into the next, from red through
   green and blue back to red.  At each tick one color is a step darker and the next
   a step brighter, and the third is dark. *)

datatype msg = Tick

val period = 1000000    (* in nanoseconds *)

(* The steps of a fade. *)
val steps = 250

(* The part of the period for which a color is lit at a step.  An eye sees a dark
   light change more than a bright one, so the first steps are the small ones. *)
fun lit step = step * (15 * step + 250)

fun fade (falling, rising, dark, self : msg Process.mailbox, step) =
  case Process.receive self of
    Tick =>
      ( Pwm.set (falling, period, lit (steps - step))
      ; Pwm.set (rising, period, lit step)
      ; if step = steps then fade (rising, dark, falling, self, 1)
        else fade (falling, rising, dark, self, step + 1) )

fun main ({red : Pwm.output, green : Pwm.output, blue : Pwm.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 10, Tick))
  ; fade (red, green, blue, self, 0) )
