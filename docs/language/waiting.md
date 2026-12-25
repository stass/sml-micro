# Waiting for messages

How to write a process that has work of several steps and still answers what
it is sent meanwhile. There are six patterns; each is shown by a whole program,
which the tests build and run. The programs have no devices: a process
of each stands for the far end, a sensor or a kettle. What each
operation promises is said in [`basis/process.sml`](../../basis/process.sml) and
in [design section 12](../design/12-applications-and-processes.md).

| What the process does | Pattern |
|---|---|
| Asks, and shows whatever answer comes | [One step](#one-step) |
| Asks, and wants the answer to this question or none | [A question and its answer](#a-question-and-its-answer) |
| Carries out several steps in a fixed order | [A sequence](#a-sequence) |
| Gets the same message from a timer and from others | [A timer or another process](#a-timer-or-another-process) |
| Behaves differently from one time to the next | [Modes](#modes) |
| Serves a device or a service that others share | [A shared device](#a-shared-device) |

## Reading the programs

A process receives messages from its own mailbox, one at a time, in the order in
which they arrived. It waits by receiving, or by `Process.sleep`, which lets a time pass
for this process alone and leaves its messages where they are. A process that has nothing to
answer meanwhile, such as one that only blinks a lamp, needs no more than `sleep`; the patterns
here are for the others. For an exact rhythm use a timer, as `sendEvery` below: between two
sleeps the time of the work is added.

- `datatype message = Show | Celsius of int` lists the messages a process takes:
  `Show`, which says nothing more, and `Celsius`, which carries a number.
- `case e of A => x | B n => y` looks at what `e` is and does what stands behind
  the first line that fits. `n` names what the message carries.
- `(a; b; c)` does one thing after another. Its value is that of the last.
- `fun f x = ...` is a function, and `fn x => ...` one without a name. A loop is a
  function that ends by calling itself, which uses up no memory.
- `fun f A = ... | f (B n) = ...` says what `f` does for each kind of value it is
  given, as `case` would. `fun f ... and g ...` lets each of the two use the
  other.
- `let ... in e end` makes the names between `let` and `in`, one after another, and
  then does `e`, whose value is that of the whole.
- `{replyTo = ..., token = ...}` is a value of two parts, each with its name, and
  `val {replyTo, token} = e` gives the two parts of `e` these names.
- `_` stands for something that the program does not look at. `ignore e` does `e`
  and drops its value. `(* ... *)` is a comment.
- `SOME x` is a value that is there and `NONE` one that is not. `Ok x` is
  a success and `Err e` a failure. `()` is the value that says nothing.
- `0w1` is an unsigned number. One of the type `u32` starts again at 0 after its
  largest, where a plain number that grows too large ends the process.
- `ref 0` is a cell that holds 0, `!cell` reads it, and `cell := 1` changes it.
- `Service.send (Services.screen, 21)` sends to the process named `screen`,
  and `Process.self self` is the address at which others reach this one.
  A send does not wait: it answers `Ok ()`, or an `Err` such as the one for a
  full mailbox.

## One step

The process asks once a second, and goes back to its one `receive`. The answer is a
message like any other, and so is the reminder that a second has passed. Between the
question and the answer the process takes whatever comes, and needs nothing special for it.

```sml
datatype message = Show | Celsius of int | Stop

fun run (self : message Process.mailbox) =
  case Process.receive self of
    Show =>
      ( Service.send (Services.sensor, Process.self self)
      ; run self )
  | Celsius degrees =>
      ( Service.send (Services.screen, degrees)
      ; run self )
  | Stop => ()

fun main ((), self) =
  ( Process.sendEvery (self, Time.fromSeconds 1, Show)
  ; run self )
```

`Process.sendEvery (self, time, message)` has the message come to the process
itself, again and again, each time after that long. The manifest, the file that lists
the processes of an app and their memory, says `registrations = 1` for `main`: it
holds one such timer at a time. A process that
is late finds one `Show` waiting, not one for each second that it missed.

The rest of the program stands for the sensor, and for a screen that switches
everything off after two readings:

```sml
fun sensor ((), self : message Process.pid Process.mailbox) : unit =
  let val client = Process.receive self
  in Process.send (client, Celsius 21); sensor ((), self) end

fun screen ((), self : int Process.mailbox) =
  ( Process.receive self
  ; Process.receive self
  ; Service.send (Services.main, Stop)
  ; () )
```

Nothing here notices a sensor that never answers: this wait has no time limit. The
next pattern has one.

This is enough as long as what to do next can be read from the message alone. When it
depends on which step came before, use [a sequence](#a-sequence) or [modes](#modes).

## A question and its answer

The process asks the sensor, and takes its answer or, after 100 ms, goes on without one.
What it waits for is the answer to this question: one that comes too late never
reaches it, and cannot pass for the answer to the next question.

```sml
datatype message = Degrees of int

fun ask (self : message Process.mailbox) =
  let
    val {replyTo, token} = Reply.expect self
    val limit = Time.deadline (Time.fromMilliseconds 100)
  in
    Service.send (Services.sensor, replyTo);
    case Reply.receiveBy (self, token, limit) of
      SOME (Degrees n) => SOME n
    | NONE => NONE
  end

fun show (reading : int option) = (Service.send (Services.screen, reading); ())

fun main ((), self) = (show (ask self); show (ask self))
```

`Reply.expect self` opens a place for one answer. `replyTo` is the address of that place,
which the question carries to the sensor. `token` is its name for this process,
which waits with it. The manifest says `registrations = 1` for `main`: the place counts
as a timer does, until the answer is taken or the wait has ended without one.

The rest of the program stands for a screen, and for a sensor that answers the first
question at once and the second after a second, too late:

```sml
fun sensor ((), self : message Reply.replyTo Process.mailbox) =
  let
    val first = Process.receive self
    val second = (Reply.send (first, Degrees 21); Process.receive self)
  in
    Process.receiveBy (self, Time.deadline (Time.fromSeconds 1));
    Reply.send (second, Degrees 22);
    ()
  end

fun screen ((), self : int option Process.mailbox) : unit =
  (Process.receive self; screen ((), self))
```

The screen gets `SOME 21` and then `NONE`. What becomes of the other answers:

- **A late answer** goes nowhere. When `Reply.receiveBy` gives `NONE` it has closed the
  place in the same moment. The sensor's `Reply.send` then gives `Err Reply.Closed`, and
  the mailbox of `main` never sees the 22.
- **A second answer** to the same question goes nowhere either, with the same
  `Err Reply.Closed`. Only the first counts, whoever sent it: the sensor may pass
  `replyTo` on to another process, which then answers in its place.
- **An answer after the process that asked has ended** gives `Err Reply.Closed` too.
  A process that is started again in its place does not get it.

An answer that is accepted is never lost for want of room: its place holds it, even when
the mailbox is full. It still stands in line behind the messages that came before it. So
in a process that gets other messages too, `Reply.receiveBy` can give one of those first:
deal with it and wait again with the same `token` and the same `limit`. Do not wait for the
answer with `Process.receiveUntil`, which the next pattern uses: it closes no place, so a late
answer would come after all. To stop waiting for
another reason than the time, call `Reply.cancel token`; without it the place
stays taken and the answer still comes. That goes for a second question asked at the same
time too: a wait closes only the place whose token it was given.

## A sequence

A sensor has to be set up: reset it, wait until it is ready, ask who it is, start
it, then read it. Each step waits, and at each wait a `Stop` may come instead.

The steps are written straight down, in `reading` below. **`val* x = step` goes
on with `x` where `step` gives `Ok x`, and where it gives an `Err`, that `Err` is
at once the result of the whole `let`.** So no step has to say what happens when
an earlier one fails.

```sml
datatype command = Reset | ReadId | Start | Read
datatype message = Answer of u32 * int | Stop
datatype failure = Stopped | Failed

fun after milliseconds = Time.deadline (Time.fromMilliseconds milliseconds)

fun main ((), self : message Process.mailbox) =
  let
    val asked = ref (0w0 : u32)

    (* What every wait does with a message that it does not wait for. *)
    @nosuspend fun other Stop = SOME (Err Stopped)
      | other (Answer _) = NONE

    (* Lets the time pass. *)
    fun delay milliseconds =
      case Process.receiveUntil (self, after milliseconds, other) of
        NONE => Ok ()
      | SOME stopped => stopped

    (* Sends a command, and waits for its answer for at most 50 ms. *)
    fun ask command =
      let
        val number = !asked + 0w1
        fun take (Answer (n, value)) = if n = number then SOME (Ok value) else NONE
          | take message = other message
      in
        asked := number;
        Service.send (Services.sensor, (command, number, Process.self self));
        case Process.receiveUntil (self, after 50, take) of
          SOME result => result
        | NONE => Err Failed
      end

    fun reading () =
      let
        val* _ = ask Reset
        val* () = delay 20                  (* the sensor needs 10 *)
        val* id = ask ReadId
        val* () = if id = 66 then Ok () else Err Failed
        val* _ = ask Start
      in
        ask Read
      end

    (* Shows a reading, or gives up where a step has failed, and waits a second
       before the next. *)
    fun run () =
      case reading () of
        Ok degrees => (Service.send (Services.screen, degrees); again ())
      | Err Failed => again ()
      | Err Stopped => ()
    and again () =
      case delay 1000 of
        Ok () => run ()
      | Err _ => ()
  in
    run ()
  end
```

The rest stands for a sensor that leaves its third command
without an answer, and for a screen that switches off after two readings:

```sml
fun sensor ((), self) = serve (1, self)
and serve (count, self : (command * u32 * message Process.pid) Process.mailbox) : unit =
  let
    val (command, number, client) = Process.receive self
    val value = case command of ReadId => 66 | Read => 21 | _ => 0
  in
    if count = 3 then () else ignore (Process.send (client, Answer (number, value)));
    serve (count + 1, self)
  end

fun screen ((), self : int Process.mailbox) =
  ( Process.receive self
  ; Process.receive self
  ; Service.send (Services.main, Stop)
  ; () )
```

`Process.receiveUntil (self, time, take)` is the wait. It gives each message to
`take`, in order. `take` answers `SOME result` to end the wait with that
result, or `NONE` for a message that it has dealt with, and the wait goes on.
When the time has come the wait gives `NONE`, even if messages keep
coming. Of those that wait at that moment it takes at most the first; the others
stay in the mailbox for the next wait.

A wait can end early, by as long as one turn of a process takes. That is why the
program asks for 20 ms where the sensor needs 10; the margin has to be longer than
a turn on your board.

Five rules keep such a program right:

- **One function for the other messages.** Each wait names the message it wants and
  passes the rest to `other`, so a new kind of message is dealt with in one
  place. Work that goes on beside the sequence, such as a lamp that blinks, is a
  line of `other`; what that work has to remember is in a `ref`.
- **`other` does not wait.** Otherwise a second sequence would start in the
  middle of the first. `@nosuspend` has the compiler check it.
- **Number the questions.** An answer can come after its wait has given up. The
  number tells it from the answer to the next question.
- **Give the mailbox room.** A send to a full mailbox answers `Err Process.Full`,
  and the message is lost. So the mailbox needs room for all that can come before
  the process takes the next one, and a sender whose message must arrive, such as
  a `Stop`, looks at the answer and sends again a little later. An answer that
  stands behind other messages when the time has come is late too.
- **Say what happens to a request that comes at a bad time.** A process carries out one
  sequence at a time. While one runs, `other` refuses the request, or keeps it in a
  `ref` of an `option`, which has room for one, and the program looks there
  when the sequence ends. While none runs, the process waits with another function
  than `other`, one that ends the wait with the request.

## A timer or another process

A mailbox does not say who put a message there. Where that matters, use
`Process.receiveFrom`: its result is `{message, origin}`, and the origin is `Peer`
for a message that a process sent, and `Timer` for one that a timer of `sendEvery`
or `sendAfter` delivered. This clock moves on with each tick of its timer; when someone
presses its button, which sends the same message, it shows the time.

```sml
datatype press = Press

fun clock ((), self : press Process.mailbox) =
  let
    fun run (_, 0) = ()
      | run (seconds, presses) =
          case Process.receiveFrom self of
            {message = Press, origin = Process.Timer {missed, ...}} =>
              run (seconds + 1 + missed, presses)
          | {message = Press, ...} =>
              ( Service.send (Services.screen, seconds)
              ; run (seconds, presses - 1) )
  in
    Process.sendEvery (self, Time.fromSeconds 1, Press);
    run (0, 3)
  end
```

`missed` counts the further ticks that this one message stands for, because they came
while it was still waiting; so the clock stays right however long the process was busy.

`Timer` also holds the `token` that `sendEvery` gave, which `Process.cancel` takes.
`Peer {app}` holds the number of the app that the message came from. It does not say which
process of that app: one that wants an answer puts its address in the message, as the
question to the sensor does above. A third origin, `Reply {token}`, is that of an
answer to a question that [`Reply.expect`](#a-question-and-its-answer) opened, and a
fourth, `Device {token}`, that of a
[device that the program watches](watching.md). A
`case` that names each origin needs a clause for each of the four; one that needs only
some ends with `_`, or with a clause without an `origin` as the clock has.

`receiveFromBy` and `receiveFromIn` do the same for `receiveBy` and for `receiveIn`. If each message has a constructor of its own, as `Show` above,
the message says enough and `receive` will do.

The rest of the program presses the button three times and stands for the screen:

```sml
fun button ((), self : unit Process.mailbox) =
  let
    fun press 0 = ()
      | press n =
          ( Process.receiveBy (self, Time.deadline (Time.fromSeconds 2))
          ; Service.send (Services.clock, Press)
          ; press (n - 1) )
  in
    press 3
  end

fun screen ((), self : int Process.mailbox) : unit =
  (Process.receive self; screen ((), self))
```

## Modes

A kettle is off, heats, or keeps its water warm, and the same message means something
else in each. The mode is a value that the loop carries, and one `case` looks
at the mode and the message together. The compiler reports a pair that is
missing. `next` only decides; `run` tells the heater, after every message and
not only when the mode changes, so a command that is lost is made good by the next
message. This loop has no time limit: a real kettle also switches off when the
thermometer falls silent, which `Process.receiveBy` tells it.

```sml
datatype message = Boil of int | Celsius of int | Lifted
datatype mode = Off | Heating of int | Warm of int

(* The mode after a message. *)
fun next (mode, message) =
  case (mode, message) of
    (_, Lifted) => Off
  | (_, Boil target) => Heating target
  | (Off, Celsius _) => Off
  | (Heating target, Celsius degrees) =>
      if degrees < target then mode else Warm target
  | (Warm target, Celsius degrees) =>
      if degrees > target - 5 then mode else Heating target

fun heats (Heating _) = true
  | heats _ = false

fun run (self : message Process.mailbox, last) : unit =
  let
    val mode = next (last, Process.receive self)
  in
    Service.send (Services.heater, heats mode);
    run (self, mode)
  end

fun main ((), self) = run (self, Off)
```

The rest stands for the heater, and for a person and a thermometer:

```sml
fun heater ((), self : bool Process.mailbox) : unit =
  (Process.receive self; heater ((), self))

fun events () =
  List.app (fn message => ignore (Service.send (Services.main, message)))
    [Celsius 20, Boil 90, Celsius 60, Celsius 91, Celsius 88, Celsius 84, Lifted]
```

Give a mode what it alone needs, as `Heating` has its target
here: then no other mode can hold a stale one. Use modes when messages decide
where the process goes next, and a sequence when the program does.

## A shared device

Two processes read registers of one chip, and a read takes two steps:
choose the register, then read. If both spoke to the chip, one could choose
between the two steps of the other. So one process owns the chip, and the others send it
requests. It finishes one request before it receives the next. The
others wait in its mailbox, in order; that mailbox is the queue, and has the size
that the manifest gives it.

```sml
type answer = u32 * int             (* the request's number, and the reading *)
datatype request = Read of u32 * int * answer Process.pid

fun chip ((), self : request Process.mailbox) : unit =
  let
    val chosen = ref 0                       (* stands for the chip *)
    fun choose register = chosen := register
    fun read () = 20 + !chosen

    fun serve () =
      case Process.receive self of
        Read (number, register, client) =>
          ( choose register
          ; Process.send (client, (number, read ()))
          ; serve () )
  in
    serve ()
  end
```

The two clients, each of which numbers its requests and waits for each answer
for at most a second:

```sml
fun ask (number, register, self : answer Process.mailbox) =
  let
    val limit = Time.deadline (Time.fromSeconds 1)
  in
    Service.send (Services.chip, Read (number, register, Process.self self));
    Process.receiveUntil (self, limit,
      fn (n, value) => if n = number then SOME value else NONE)
  end

fun show (value : int option) = (Service.send (Services.screen, value); ())

fun room ((), self) = (show (ask (0w1, 1, self)); show (ask (0w2, 1, self)))
fun oven ((), self) = show (ask (0w1, 2, self))

fun screen ((), self : int option Process.mailbox) : unit =
  (Process.receive self; screen ((), self))
```

If a request takes several steps with waits, the owner carries out each as
[a sequence](#a-sequence). Its waits then take the next requests out of the
mailbox, which is no longer the queue: `other` has to refuse them or keep them.
To give a process of its own to each kind of work is often the simplest way to do two
things at once.
