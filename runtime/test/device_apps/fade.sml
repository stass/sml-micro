(* An LED with its resistor on D5 fades up and down: a wave of a thousandth of a
   second, whose high time is the brightness. *)

datatype msg = Tick

val period = 1000000    (* in nanoseconds *)

fun fade (_, _, _, _, 0) = ()
  | fade (led, self : msg Process.mailbox, level, step, left) =
      case Process.receive self of
        Tick =>
          let
            val level = level + step
            val step = if level = 0 orelse level = 100 then ~step else step
          in
            Pwm.set (led, period, level * (period div 100));
            fade (led, self, level, step, left - 1)
          end

fun main ({led : Pwm.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; fade (led, self, 0, 10, 24) )
