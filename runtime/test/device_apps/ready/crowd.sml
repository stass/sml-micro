(* A lamp beside many processes that wait, some of which end one after another, a
   second apart: each end changes what the firmware has to say of them all. *)

datatype msg = Tick

fun blink (led, self : msg Process.mailbox, on) =
  case Process.receive self of
    Tick => (Pin.set (led, on); blink (led, self, not on))

fun main ({led : Pin.output}, self) : unit =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 100, Tick))
  ; blink (led, self, true) )

fun waits (self : msg Process.mailbox, 0) = ()
  | waits (self, ticks) =
      case Process.receive self of Tick => waits (self, ticks - 1)

fun idler ((), self : msg Process.mailbox) = waits (self, 1)

fun ends (self : msg Process.mailbox, seconds) =
  ( ignore (Process.sendEvery (self, Time.fromMilliseconds 1000, Tick))
  ; waits (self, seconds) )

fun ends1 ((), self : msg Process.mailbox) = ends (self, 1)
fun ends2 ((), self : msg Process.mailbox) = ends (self, 2)
fun ends3 ((), self : msg Process.mailbox) = ends (self, 3)
fun ends4 ((), self : msg Process.mailbox) = ends (self, 4)
fun ends5 ((), self : msg Process.mailbox) = ends (self, 5)
fun ends6 ((), self : msg Process.mailbox) = ends (self, 6)
fun ends7 ((), self : msg Process.mailbox) = ends (self, 7)
fun ends8 ((), self : msg Process.mailbox) = ends (self, 8)
fun ends9 ((), self : msg Process.mailbox) = ends (self, 9)
fun ends10 ((), self : msg Process.mailbox) = ends (self, 10)
fun ends11 ((), self : msg Process.mailbox) = ends (self, 11)
fun ends12 ((), self : msg Process.mailbox) = ends (self, 12)
