(* A potentiometer between the supply and ground, its wiper on A0, sets how bright an
   LED on D5 is.  A turn that would not show is left out, and at the end the voltage
   says which half of its way the knob is in. *)

datatype msg = Tick

val period = 1000000    (* a thousandth of a second, in nanoseconds *)

fun light (led, level) =
  case Pwm.set (led, period, level * 1000) of
    Ok () => ()
  | Err Pwm.Set.Range => ()

fun follow (_, _, _, _, 0) = ()
  | follow (knob, led, self : msg Process.mailbox, last, left) =
      case Process.receive self of
        Tick =>
          let val level = Analog.read knob * 1000 div 65535 in
            if abs (level - last) < 2 then ()
            else light (led, level);
            follow (knob, led, self, level, left - 1)
          end

fun main ({knob : Analog.input, led : Pwm.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; follow (knob, led, self, ~2, 12)
  ; light (led, if Analog.microvolts knob > 1650000 then 1000 else 0) )
