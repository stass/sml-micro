(* An LED that is on while a button, which joins its pin to ground, is held down. *)

datatype message = Changed

fun run (button, led, inbox : message Process.mailbox) =
  ( case Process.receive inbox of Changed => ()
  ; Pin.set (led, not (Pin.read button))
  ; run (button, led, inbox) )

fun main ({button : Pin.input, led : Pin.output}, inbox) : unit =
  ( ignore (Process.watch (button, inbox, Changed))
  ; run (button, led, inbox) )
