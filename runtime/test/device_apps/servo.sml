(* A hobby servo on D5 goes from one end of its travel to the other in steps of 30
   degrees, is asked for less than it has, and goes to the middle.  It takes a
   pulse each 20 ms, of 1 ms at one end and 2 ms at the other. *)

datatype msg = Tick

fun turnTo (servo, degrees) =
  Pwm.set (servo, 20000000, 1000000 + degrees * 1000000 div 180)

fun sweep (servo, self : msg Process.mailbox, degrees) =
  if degrees > 180 then ()
  else
    case Process.receive self of
      Tick =>
        case turnTo (servo, degrees) of
          Ok () => sweep (servo, self, degrees + 30)
        | Err Pwm.Set.Range => ()

(* A full turn back is a high time below 0, and is refused. *)
fun main ({servo : Pwm.output}, self) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick))
  ; sweep (servo, self, 0)
  ; case turnTo (servo, ~360) of
      Ok () => ()
    | Err Pwm.Set.Range => ignore (turnTo (servo, 90)) )
