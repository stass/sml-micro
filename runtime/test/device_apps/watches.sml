(* The watches of four devices of three kinds, each with a message of its own, set
   by one function that takes a device of any kind.  Each is told once when its
   watch is set, whatever came before, and then when its device signals and no
   other: a probe by an operation, a strip when the frame that a set was refused
   for is over, and a pin never.  A second watch takes the place of the first, and
   none is told after its watch was canceled. *)

datatype msg = Pin | Left | Right of string | Strip | Again | Stop

fun wrong (_ : string) = General.unreachable ()

fun text Pin = "pin"
  | text Left = "left"
  | text (Right who) = "right " ^ who
  | text Strip = "strip"
  | text Again = "again"
  | text Stop = "stop"

fun same (a, b) = text a = text b

fun watched (device, inbox : msg Process.mailbox, message) =
  let val token = Process.watch (device, inbox, message) in
    case Process.receiveFrom inbox of
      {message = told, origin = Process.Device {token = by}} =>
        if same (told, message) andalso by = token then token
        else wrong "the message of another watch"
    | {origin = Process.Timer _, ...} => wrong "a timer's message"
    | {origin = Process.Peer _, ...} => wrong "a process's message"
    | {origin = Process.Reply _, ...} => wrong "an answer"
  end

fun expect (inbox, message) =
  if same (Process.receive inbox, message) then () else wrong "the message of a signal"

fun main ({led : Pin.output, left : Probe.device, right : Probe.device, strip : ColorLed.strip},
          inbox : msg Process.mailbox) =
  let
    val _ = watched (led, inbox, Pin)
    val first = watched (left, inbox, Left)
    val second = watched (right, inbox, Right "of two")
    val _ = watched (strip, inbox, Strip)
  in
    Pin.set (led, true);
    Probe.drop right;
    expect (inbox, Right "of two");
    Probe.drop left;
    expect (inbox, Left);
    case ColorLed.show strip of Ok () => () | Err _ => wrong "a first frame";
    case ColorLed.set (strip, 0, 0wx102030) of
      Err ColorLed.Set.Busy => expect (inbox, Strip)
    | _ => wrong "a frame on the wire";
    case ColorLed.set (strip, 0, 0wx102030) of Ok () => () | Err _ => wrong "a frame that is over";
    ignore (watched (left, inbox, Again));
    Process.cancel first;
    Probe.drop left;
    expect (inbox, Again);
    Process.cancel second;
    Probe.drop right;
    ignore (Process.sendAfter (inbox, Time.fromMilliseconds 2, Stop));
    expect (inbox, Stop)
  end
