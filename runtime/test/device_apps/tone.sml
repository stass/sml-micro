(* A scale on a small speaker on D5: a square wave of each pitch, and silence, a
   high time of 0, at the end. *)

datatype msg = Next

val silence = 1000000

fun tone (speaker, hertz) =
  let val period = 1000000000 div hertz in Pwm.set (speaker, period, period div 2) end

fun play (speaker, _, []) = ignore (Pwm.set (speaker, silence, 0))
  | play (speaker, self : msg Process.mailbox, hertz :: rest) =
      ( tone (speaker, hertz)
      ; case Process.receive self of Next => play (speaker, self, rest) )

fun main ({speaker : Pwm.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Next))
  ; play (speaker, self, [262, 294, 330, 349, 392, 440, 494, 523]) )
