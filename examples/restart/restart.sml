(* Two processes.  One blinks an LED.  The other makes a mistake every four
   seconds, and is started again each time.  The LED never misses a beat. *)

(* On, wait, off, wait, and again. *)
fun blink led : unit =
  (Pin.set (led, true);
   Process.sleep (Time.fromMilliseconds 250);
   Pin.set (led, false);
   Process.sleep (Time.fromMilliseconds 250);
   blink led)

fun main ({led : Pin.output}, _ : unit Process.mailbox) =
  blink led

(* Counts 3, 2, 1, 0 and divides by each.  Nobody can divide by 0, so the
   process ends there, and this line is the one that the console names. *)
fun share left : unit =
  (Process.sleep (Time.fromMilliseconds 1000);
   ignore (60 div left);
   share (left - 1))

(* A process that is started again starts here, with nothing of what it knew:
   it counts from 3 once more. *)
fun careless ((), _ : unit Process.mailbox) =
  share 3
