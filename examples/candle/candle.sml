(* A candle on the color LED of a board.

   Three processes run at once.  One is the candle.  The other two behave badly,
   and the candle burns on beside them. *)

datatype message = Tick


(* The candle.  A level says how bright the flame is, from 0 to 255.  It stays low,
   because the LED is glaring. *)

fun flame level = Color.dim (Color.rgb (255, 90, 0), level)

(* The next in a row of numbers from 0 to 65535 that looks like chance. *)
fun next number = (number * 25173 + 13849) mod 65536

(* At each tick the flame goes half of the way to a level from 10 to 41.  A strip
   can have many LEDs, counted from 0; this one has LED 0 alone. *)
fun burn (led, inbox, level, number) =
  case Process.receive inbox of
    Tick =>
      let
        val goal = 10 + number div 2048
        val level = (level + goal) div 2
      in
        ColorLed.set (led, 0, flame level);
        ColorLed.show led;
        burn (led, inbox, level, next number)
      end

fun candle ({led : ColorLed.strip}, inbox : message Process.mailbox) : unit =
  (Process.sendEvery (inbox, Time.fromMilliseconds 50, Tick);
   burn (led, inbox, 20, 1))


(* This process counts forever and never waits.  It takes no messages, but has to
   say of which type they would be. *)

fun count n = count (if n = 1000 then 0 else n + 1)

fun busy ((), _ : message Process.mailbox) : unit = count 0


(* This process divides by zero after ten seconds.  That ends it, and it alone. *)

fun share (cakes, guests) = cakes div guests

fun faulty ((), inbox) =
  (Process.sendAfter (inbox, Time.fromMilliseconds 10000, Tick);
   case Process.receive inbox of
     Tick => ignore (share (12, 0)))
