(* An LED that is on while a button is held down, for five changes of the button,
   which joins its pin to ground.  The first message comes with the watch. *)

datatype message = Changed

fun follow (_, _, _, 0) = ()
  | follow (button, led, inbox : message Process.mailbox, left) =
      case Process.receive inbox of
        Changed =>
          let val high = Pin.read button in
            Pin.set (led, not high);
            follow (button, led, inbox, left - 1)
          end

fun main ({button : Pin.input, led : Pin.output}, inbox) =
  ( ignore (Process.watch (button, inbox, Changed))
  ; follow (button, led, inbox, 6) )
