(* Time, and Process: messages between the processes of an app, and the time
   that a process waits for one or asks to be sent one.

   A `Time.duration` is a length of time and a `Time.instant` a point on the
   engine's clock, which starts with the engine, never goes back, and knows no
   date.  `fromSeconds`, `fromMilliseconds` and `fromMicroseconds` make a
   duration; a negative count ends the process with the fault `Overflow`.
   `deadline d` is the instant a duration `d` from now, `compare (a, b)` is
   `LESS` where `a` is the earlier one, and `reached t` says whether `t` has
   come.  "Now" is the engine's last reading of its clock, which can be older
   than the call by as long as one turn of a process takes, so a wait can end
   early by that much: it is no delay for hardware.

   A `'a pid` is the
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
   ends the process with the fault `RegionLimit` where there is less.

   `receiveBy (mailbox, t)` is `SOME` of the message that arrived first, or
   `NONE` where the mailbox is empty once the instant `t` has come.  A message
   that waits is taken even after `t`, so `NONE` says that nothing came, not
   that time is up: a loop that must stop at `t` asks `Time.reached t` as well.
   Make the instant before the loop; one made inside it starts the time again at
   every message.

   `receiveFrom`, `receiveFromIn` and `receiveFromBy` are `receive`, `receiveIn`
   and `receiveBy` that also say where the message came from: their result is
   `{message, origin}`, or the option of it.  The origin is `Peer {app}` for a
   message that a process sent, with the number of the app that sent it, which
   does not say which of its processes did; a process that wants an answer puts
   its own address in the message.  It is `Timer {token, missed}` for one that a
   timer of `sendAfter` or `sendEvery` delivered, with the token that they gave.
   `missed` counts the further times that the timer came due while its message
   waited, all of which this one message stands for.  An origin that
   `receiveFromIn` gives stays in the region; what it holds, taken out by a
   pattern, may leave.

   `receiveUntil (mailbox, t, take)` gives `take` each message in the order
   they arrived, until `take` answers `SOME r`, which is the result, or until
   the instant `t` has come, which is `NONE`: of the messages that wait at `t`
   it takes at most the first, so a mailbox that is never empty does not hold it
   past `t`.  It is not for a reply target, whose timeout must close the target
   in the same step.

   `sendAfter (mailbox, d, message)` has a copy of the message arrive in the
   process's own mailbox once the duration `d` has passed, and `sendEvery` again
   after each further `d`, counted from when the last one was due and not from
   when it was taken.  Periods that pass while one of its messages waits become
   that one message.  A duration of zero counts as the shortest that the clock
   can tell.  Each holds one of the `registrations` that the manifest gives the
   process, `sendAfter` until its message is taken, and ends the process with the
   fault `Quota` where none is free or the message is longer than the app allows.
   `cancel token` ends the one that gave the token, and no message of it arrives
   afterwards, not even one that waits already; where it is over, nothing
   happens.  Let go of a token once its last message has come: after very many
   registrations another can have the same. *)

local
  (* The two types stand for unsigned 64-bit counts, of microseconds and of
     ticks, which nothing outside this declaration can tell. *)
  structure Time :> sig
    type duration
    type instant
    val duration : u64 -> duration
    val microseconds : duration -> u64
    val ticks : instant -> u64
    val deadline : duration -> instant
    val reached : instant -> bool
  end = struct
    type duration = u64
    type instant = u64
    fun duration (n : u64) = n
    fun microseconds (n : u64) = n
    fun ticks (n : u64) = n
    fun deadline duration = Primitive.timeDue duration
    fun reached (instant : u64) = deadline 0w0 >= instant
  end
in
  structure Process = struct
    open Primitive.Process

    val send = Primitive.processSend
    val receive = Primitive.processReceive
    val receiveIn = Primitive.processReceiveIn
    val receiveFrom = Primitive.processReceiveFrom
    val receiveFromIn = Primitive.processReceiveFromIn
    val self = Primitive.processSelf

    fun receiveBy (mailbox, instant) =
      Primitive.processReceiveBy (mailbox, Time.ticks instant)
    fun receiveFromBy (mailbox, instant) =
      Primitive.processReceiveFromBy (mailbox, Time.ticks instant)
    fun receiveUntil (mailbox, instant, take) =
      let
        fun wait () =
          case receiveBy (mailbox, instant) of
            NONE => NONE
          | SOME message =>
              case take message of
                NONE => if Time.reached instant then NONE else wait ()
              | result => result
      in
        wait ()
      end
    fun sendAfter (mailbox, delay, message) =
      Primitive.processSendAfter (mailbox, Time.microseconds delay, message)
    fun sendEvery (mailbox, period, message) =
      Primitive.processSendEvery (mailbox, Time.microseconds period, message)
    val cancel = Primitive.processCancel
  end

  (* Last, since it hides the structure above. *)
  structure Time = struct
    type duration = Time.duration
    type instant = Time.instant

    (* The greatest count, 2^31 - 1 seconds, is far below 2^64 microseconds. *)
    fun fromMicroseconds n = Time.duration (U64.fromInt n)
    fun fromMilliseconds n = Time.duration (U64.fromInt n * 0w1000)
    fun fromSeconds n = Time.duration (U64.fromInt n * 0w1000000)

    val deadline = Time.deadline
    fun compare (a, b) = U64.compare (Time.ticks a, Time.ticks b)
    val reached = Time.reached
  end
end
