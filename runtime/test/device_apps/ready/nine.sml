(* A process with a mailbox and a timer, whose stack is a few words. *)
fun main ((), self) =
  (ignore (Process.sendEvery (self, Time.fromMilliseconds 1, ()));
   Process.receive self)
