(* Blinks an LED twice a second, for as long as the board has power.
   The LED's pin is named in the file beside this one that ends in .toml. *)

(* On, wait, off, wait, and again: a loop is a function that calls itself.
   Process.receive waits for the next tick.  "unit" means: gives no result. *)
fun blink (led, ticks) : unit =
  (Pin.set (led, true);
   Process.receive ticks;
   Pin.set (led, false);
   Process.receive ticks;
   blink (led, ticks))

(* The program starts here.  First it asks for a tick every 250 milliseconds:
   change 250 to change the speed.  A tick is a message that says nothing: (). *)
fun main ({led : Pin.output}, ticks) =
  (Process.sendEvery (ticks, Time.fromMilliseconds 250, ());
   blink (led, ticks))
