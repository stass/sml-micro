(* A process fills its own mailbox: the ring of 48 bytes takes three records
   of an int, refuses the fourth, and has room again for as many as are
   received, which come in the order they were sent. *)

fun wrong (_ : string) = General.unreachable ()

fun fill (n, me : int Process.pid) =
  case Process.send (me, n) of
    Ok () => fill (n + 1, me)
  | Err Process.Full => n
  | Err _ => wrong "a send failed otherwise"

fun drain (from, upto, self : int Process.mailbox) =
  if from = upto then ()
  else if Process.receive self = from then drain (from + 1, upto, self)
  else wrong "another number came"

fun rounds (0, _, _) = ()
  | rounds (n, first, self : int Process.mailbox) =
      let
        val next = fill (first, Process.self self)
      in
        if next <> first + 1 then wrong "one receive did not make room for one"
        else (drain (next - 3, next - 2, self); rounds (n - 1, next, self))
      end

fun main ((), self : int Process.mailbox) =
  if fill (0, Process.self self) <> 3 then wrong "the ring took another count"
  else (drain (0, 1, self); rounds (10, 3, self); drain (11, 13, self))
