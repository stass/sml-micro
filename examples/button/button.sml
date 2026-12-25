(* Each press of a button lights the color LED of the board, or puts it out.

   Nothing is wired: the button is the board's own, printed BOOT. *)

datatype message = Changed | Rested

fun show (led, lit) =
  (ColorLed.set (led, 0, if lit then Color.rgb (0, 40, 60) else Color.rgb (0, 0, 0));
   ColorLed.show led)

(* The metal of a button bounces: at a press it closes and opens a few times before it
   rests.  So a change only starts a timer, and the pin is read when that has run out.
   No other change is told until the pin is read. *)
fun run (button, led, inbox, lit, down) =
  case Process.receive inbox of
    Changed =>
      (Process.sendAfter (inbox, Time.fromMilliseconds 20, Rested);
       run (button, led, inbox, lit, down))
  | Rested =>
      let
        val down_now = not (Pin.read button)   (* a pressed button joins the pin to ground *)
        val lit = if down_now andalso not down then not lit else lit
      in
        show (led, lit);
        run (button, led, inbox, lit, down_now)
      end

fun main ({button : Pin.input, led : ColorLed.strip}, inbox) =
  (Process.watch (button, inbox, Changed);
   run (button, led, inbox, false, false))
