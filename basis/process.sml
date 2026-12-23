(* Process: messages between the processes of an app.  A `'a pid` is the
   address of one process whose messages have the type `'a`; it is itself
   sendable inside the app.  `send (pid, message)` copies the message into the
   mailbox of the process and never waits: `Err Closed` where the process has
   ended, `Err TooLarge` for a message that can never fit, and `Err Full` where
   the mailbox has no room now, the one refusal worth retrying.  Sending tells
   nothing of whether the message is ever taken.  A type that no message may
   have is refused where the program sends it. *)

structure Process = struct
  open Primitive.Process

  val send = Primitive.processSend
end
