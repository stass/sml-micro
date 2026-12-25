(* Blinks an LED twice a second, for as long as the board has power.
   The LED's pin is named in the file beside this one that ends in .toml. *)

(* On, wait, off, wait, and again: a loop is a function that calls itself.
   Change 250, thousandths of a second, to change the speed.  "unit" means:
   gives no result. *)
fun blink led : unit =
  (Pin.set (led, true);
   Process.sleep (Time.fromMilliseconds 250);
   Pin.set (led, false);
   Process.sleep (Time.fromMilliseconds 250);
   blink led)

(* The program starts here.  It is given the LED, and a mailbox for messages from
   other programs, which it does not use: that is what _ says. *)
fun main ({led : Pin.output}, _ : unit Process.mailbox) =
  blink led
