(* A process that waits for its own timers and for a neighbor's messages, and
   tells them apart by their origin: a timer that fires once, one that repeats
   and is served late, and one that is canceled before its time or after it.
   Whether a tick is late, and which side of its time a timer is canceled on, is
   the clock's to say, and either way the process ends the same: the ticks are
   counted, however many one message stands for. *)

fun wrong (_ : string) = General.unreachable ()

datatype event = Tick of int | Alarm of string | Word of int

val period = 2

fun ms n = Time.fromMilliseconds n

fun work 0 = ()
  | work n = work (n - 1)

fun once (n, self : event Process.mailbox) =
  let
    val timer = Process.sendAfter (self, ms 1, Alarm ("alarm " ^ Int.toString n))
  in
    case Process.receiveFrom self of
      {message = Alarm text, origin = Process.Timer {token, missed}} =>
        if token = timer andalso missed = 0 andalso text = "alarm " ^ Int.toString n then ()
        else wrong "another alarm came"
    | _ => wrong "the alarm did not come"
  end

(* Takes one tick and gives how many it stood for. *)
fun tick (n, timer, self : event Process.mailbox) =
  case Process.receiveFrom self of
    {message = Tick m, origin = Process.Timer {token, missed}} =>
      if token = timer andalso m = n then missed + 1 else wrong "another tick came"
  | _ => wrong "the tick did not come"

fun every (n, self : event Process.mailbox) =
  let
    val count = 6
    val last = Time.deadline (ms (count * period))
    val timer = Process.sendEvery (self, ms period, Tick n)
    fun take left = if left <= 0 then () else (work 900; take (left - tick (n, timer, self)))
  in
    take count;
    if Time.reached last then () else wrong "ticks came early";
    Process.cancel timer;
    (* Its token names nothing any more. *)
    Process.cancel timer
  end

(* One that is canceled delivers nothing, whether it has fired or not. *)
fun canceled (late, self : event Process.mailbox) =
  let
    val timer = Process.sendAfter (self, ms 1, Alarm "canceled")
  in
    if late then work 900 else ();
    Process.cancel timer;
    case Process.receiveBy (self, Time.deadline (ms 2)) of
      NONE => ()
    | SOME _ => wrong "a canceled timer delivered"
  end

fun words (0, _) = ()
  | words (n, self : event Process.mailbox) =
      (case Service.send (Services.neighbor, n) of
         Ok () => ()
       | Err _ => wrong "the neighbor did not take the word";
       case Process.receiveFrom self of
         {message = Word m, origin = Process.Peer _} =>
           if m = n + 1 then words (n - 1, self) else wrong "another word came"
       | _ => wrong "the word did not come")

fun rounds (0, _) = ()
  | rounds (n, self : event Process.mailbox) =
      (once (n, self);
       every (n, self);
       canceled (false, self);
       canceled (true, self);
       words (2, self);
       rounds (n - 1, self))

fun watcher ((), self : event Process.mailbox) =
  (rounds (3, self);
   case Service.send (Services.neighbor, 0) of
     Ok () => ()
   | Err _ => wrong "the neighbor did not take the end")

fun neighbor ((), self : int Process.mailbox) =
  case Process.receive self of
    0 => ()
  | n =>
      (case Service.send (Services.watcher, Word (n + 1)) of
         Ok () => neighbor ((), self)
       | Err _ => wrong "the watcher did not take the word")
