(* A lamp that draws when a color comes and at no tick.  Each color that it shows it
   sends itself the next at once, until one comes while the last is still on its way
   to the LED, which refuses it.  The lamp is told when that is worth another attempt,
   so the LED shows the color that came last.  One that stays old for a tenth of a
   second ends the program with a fault, and so does an LED that refuses none. *)

datatype msg = Show of int | Ready

val most = 200    (* the colors to try *)

(* Whether the LED took the color numbered n. *)
fun draws (led, n) =
  case ColorLed.set (led, 0, Color.dim (Color.wheel (n * 80 mod 256), 24)) of
    Ok () => (case ColorLed.show led of Ok () => true | Err ColorLed.Show.Busy => false)
  | Err ColorLed.Set.Busy => false
  | Err ColorLed.Set.Range => false

(* The lamp has the color numbered n to show, and refused says whether the LED has
   refused a color after the first, which the frame of the start can delay. *)
fun light (led, inbox, n, refused) =
  let
    fun draw n =
      if not (draws (led, n)) then light (led, inbox, n, n > 0)
      else if refused then ()
      else if n = most then General.unreachable ()
      else
        ( ignore (Process.send (Process.self inbox, Show (n + 1)))
        ; light (led, inbox, n, false) )
  in
    case Process.receiveBy (inbox, Time.deadline (Time.fromMilliseconds 100)) of
      SOME (Show next) => draw next
    | SOME Ready => if refused orelse n = 0 then draw n else light (led, inbox, n, refused)
    | NONE => General.unreachable ()
  end

fun main ({led : ColorLed.strip}, inbox) =
  ( ignore (Process.watch (led, inbox, Ready))
  ; light (led, inbox, 0, false) )
