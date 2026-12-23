(* Two processes hand a number back and forth, each waiting for the other. *)

fun wrong (_ : string) = General.unreachable ()

datatype ball = Ping of int * int Process.pid | Stop

fun play (count, self : ball Process.mailbox) =
  case Process.receive self of
    Ping (n, from) =>
      (case Process.send (from, n + 1) of
         Ok () => play (count + 1, self)
       | Err _ => wrong "the asker did not take the answer")
  | Stop => if count = 20 then () else wrong "the player missed a turn"

fun player ((), self : ball Process.mailbox) = play (0, self)

fun rally (n, self : int Process.mailbox) =
  if n = 20 then
    case Service.send (Services.player, Stop) of
      Ok () => ()
    | Err _ => wrong "the player did not take the end"
  else
    case Service.send (Services.player, Ping (n, Process.self self)) of
      Ok () =>
        if Process.receive self = n + 1 then rally (n + 1, self)
        else wrong "another number came back"
    | Err _ => wrong "the player did not take the number"

fun asker ((), self : int Process.mailbox) = rally (0, self)
