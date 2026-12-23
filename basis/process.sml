(* Process: messages between the processes of an app.  A `'a pid` is the
   address of one process whose messages have the type `'a`; it is itself
   sendable inside the app.  `=` and `<>` compare two addresses: they are equal
   when they name the same process, never a later one in its place.
   `send (pid, message)` copies the message into the mailbox of the process
   and never waits: `Err Closed` where the process has ended, `Err TooLarge` for a message that can never fit, and `Err Full` where
   the mailbox has no room now, the one refusal worth retrying.  Sending tells
   nothing of whether the message is ever taken.  A type that no message may
   have is refused where the program uses it.

   A `'a mailbox` is where the messages of the process itself wait.  The
   process is given it when it starts; nothing else makes one, and no message
   holds one, so a process receives only its own messages.  `self mailbox` is
   the address others send to.

   `receive mailbox` takes the message that arrived first, whatever its value,
   and waits only while the mailbox is empty.  It never looks past the first
   message for one that a pattern wants, as Erlang's `receive` does: a message
   that the program has no use for now is taken all the same, and the program
   keeps it or drops it.  Two messages from one process arrive in the order
   they were sent.  `receiveIn (r, mailbox)` does the same and makes the
   message in the region `r`, so the message ends with the region.  It needs
   room in `r` for the largest message of the type, whichever one arrives, and
   ends the process with the fault `RegionLimit` where there is less. *)

structure Process = struct
  open Primitive.Process

  val send = Primitive.processSend
  val receive = Primitive.processReceive
  val receiveIn = Primitive.processReceiveIn
  val self = Primitive.processSelf
end
