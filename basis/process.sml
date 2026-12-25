(* Time; Process: messages between the processes of an app, and the time that a
   process waits for one or asks to be sent one; and Reply: the answer to one
   question.

   A `Time.duration` is a length of time and a `Time.instant` a point on the
   engine's clock, which starts with the engine, never goes back, and knows no
   date.  `fromSeconds`, `fromMilliseconds` and `fromMicroseconds` make a
   duration; a negative count ends the process with the fault `Overflow`.
   `deadline d` is the instant a duration `d` from now, `compare (a, b)` is
   `LESS` where `a` is the earlier one, and `reached t` says whether `t` has
   come.  "Now" is the engine's last reading of its clock, which can be older
   than the call by as long as one turn of a process takes, so a wait until an
   instant can end early by that much: for a delay that must not be shorter there is
   `Process.sleep`.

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
   timer of `sendAfter` or `sendEvery` delivered, with the token that they gave,
   `Reply {token}` for an answer, with the token that `Reply.expect` gave, and
   `Device {token}` for a device's signal, with its watch's.  `=` compares two.
   `missed` counts the further times that the timer came due while its message
   waited, all of which this one message stands for.  An origin that
   `receiveFromIn` gives stays in the region; what it holds, taken out by a
   pattern, may leave.

   `receiveUntil (mailbox, t, take)` gives `take` each message in the order
   they arrived, until `take` answers `SOME r`, which is the result, or until
   the instant `t` has come, which is `NONE`: of the messages that wait at `t`
   it takes at most the first, so a mailbox that is never empty does not hold it
   past `t`.  Its `NONE` leaves a reply target open, whose answer still comes:
   wait for one with `Reply.receiveBy`.

   `sleep d` lets the duration `d` pass, for this process and no other.  It
   never ends early; it ends late by the time that the other work of the board
   takes, and by a little even for a duration of zero.  Messages that arrive
   meanwhile wait in the mailbox in their order, and do not end it.  Between two
   sleeps the time of the work is added: for an exact rhythm use `sendEvery`.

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
   registrations another can have the same.

   A `'k device` is a device of the board that the process holds, of the kind
   that `'k` stands for: the type of a kind, such as `Pin.output`, is one.  A
   process is handed its devices when it starts; nothing else makes one, and no
   message holds one.  `watch (device, mailbox, message)` has a copy of the
   message arrive whenever an operation of the device that found nothing to do
   is worth another attempt, and once when the watch is set.  It proves nothing:
   the operation says what there is, and messages that wait are one.  A second
   watch of a device takes the place of the first.  A watch holds a registration
   as a timer does, until `cancel token`, and ends the process as a timer does
   where none is free or the message is too long; a class whose project file
   states no `registrations` has one for each of its devices of a kind that the
   program watches, beside those for timers and reply targets.

   `Reply.expect mailbox` opens a reply target, the place of one answer to this
   process: `replyTo`, which goes to another process of the app in the question,
   and `token`, by which this process knows it.  Whoever has `replyTo` answers
   with `Reply.send (replyTo, message)`, where the message has the type of the
   asking process's own messages.  Only the first answer is taken.  It arrives in
   the mailbox behind the messages that wait there, and it has its room, so it
   finds no mailbox full: `Err Closed` where nobody waits for it any more, since
   the target was answered, canceled or given up or its process has ended, and
   `Err TooLarge` where the message can never fit.  An answer that is refused
   reaches nobody.

   `Reply.receiveBy (mailbox, token, t)` is `Process.receiveBy (mailbox, t)`,
   but where it gives `NONE` it has also closed the target, so no answer comes
   later; `Reply.receiveFromBy` likewise.  Like every receive it takes the
   message that arrived first, which need not be the answer.  `Reply.cancel
   token` closes the target too, and drops an answer that waits.  A target holds
   one of the process's `registrations` from `expect` until its answer is taken
   or it is closed; `expect` ends the process with the fault `Quota` where none
   is free. *)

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
    fun sleep duration =
      (* The first wait ends at a reading of the clock made after this call: the
         one before it can be older, and the pause counted from it too short. *)
      ( Primitive.processSleep (Time.ticks (Time.deadline (Time.duration 0w0)))
      ; Primitive.processSleep (Time.ticks (Time.deadline duration)) )
    fun sendAfter (mailbox, delay, message) =
      Primitive.processSendAfter (mailbox, Time.microseconds delay, message)
    fun sendEvery (mailbox, period, message) =
      Primitive.processSendEvery (mailbox, Time.microseconds period, message)
    val watch = Primitive.processWatch
    val cancel = Primitive.processCancel
  end

  structure Reply = struct
    open Primitive.Reply

    val expect = Primitive.replyExpect
    val send = Primitive.replySend
    val cancel = Primitive.replyCancel

    fun receiveBy (mailbox, token, instant) =
      Primitive.replyReceiveBy (mailbox, token, Time.ticks instant)
    fun receiveFromBy (mailbox, token, instant) =
      Primitive.replyReceiveFromBy (mailbox, token, Time.ticks instant)
  end

  (* Last, since it hides the structure that the ones above use. *)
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
