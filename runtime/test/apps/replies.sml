(* A client asks a server and waits for the one answer until an instant: for an
   answer that comes, for one that comes only after the client has given up and
   that nobody takes, and for one whose target the client has canceled.  Two
   questions are open at once, and the later is answered first.  What each wait
   finds hangs on no clock's speed, short of an exchange that takes the longest
   wait: the server holds an answer until it is told. *)

fun wrong (_ : string) = General.unreachable ()

type answer = int * string

datatype request =
    Ask of int * answer Reply.replyTo
  | Hold of int * answer Reply.replyTo
  | Release of bool
  | Stop

fun answer (n, replyTo : answer Reply.replyTo) =
  case Reply.send (replyTo, (n + n, "answer " ^ Int.toString n)) of
    Ok () => true
  | Err Reply.Closed => false
  | Err Reply.TooLarge => wrong "the answer is too large"

fun serve (held, self : request Process.mailbox) =
  case Process.receive self of
    Ask asked => if answer asked then serve (held, self) else wrong "nobody took the answer"
  | Hold asked => serve (SOME asked, self)
  | Release taken =>
      (case held of
         SOME asked =>
           if answer asked = taken then serve (NONE, self) else wrong "a late answer was taken"
       | NONE => wrong "nothing was held")
  | Stop => ()

fun server ((), self : request Process.mailbox) = serve (NONE, self)

fun ask request =
  case Service.send (Services.server, request) of
    Ok () => ()
  | Err _ => wrong "the server did not take the request"

fun within milliseconds = Time.deadline (Time.fromMilliseconds milliseconds)

(* The longest wait, which an answer always ends. *)
val patience = 60000

fun expect (n, token, self : answer Process.mailbox) =
  case Reply.receiveBy (self, token, within patience) of
    SOME (twice, text) =>
      if twice = n + n andalso text = "answer " ^ Int.toString n then ()
      else wrong "another answer came"
  | NONE => wrong "no answer came"

fun answered (n, self : answer Process.mailbox) =
  let
    val {replyTo, token} = Reply.expect self
  in
    ask (Ask (n, replyTo));
    expect (n, token, self)
  end

(* The client gives up, and its target is closed to the answer. *)
fun late (n, self : answer Process.mailbox) =
  let
    val {replyTo, token} = Reply.expect self
  in
    ask (Hold (n, replyTo));
    case Reply.receiveBy (self, token, within 2) of
      NONE => ask (Release false)
    | SOME _ => wrong "an answer came"
  end

fun canceled (n, self : answer Process.mailbox) =
  let
    val {replyTo, token} = Reply.expect self
  in
    ask (Hold (n, replyTo));
    Reply.cancel token;
    ask (Release false)
  end

(* The answer to the question that was held comes behind the other. *)
fun two (n, self : answer Process.mailbox) =
  let
    val first = Reply.expect self
    val second = Reply.expect self
  in
    ask (Hold (n, #replyTo first));
    ask (Ask (n + 1, #replyTo second));
    ask (Release true);
    expect (n + 1, #token second, self);
    expect (n, #token first, self)
  end

fun rounds (0, _) = ask Stop
  | rounds (n, self : answer Process.mailbox) =
      (answered (n, self);
       late (n, self);
       canceled (n, self);
       two (n, self);
       rounds (n - 1, self))

fun client ((), self : answer Process.mailbox) = rounds (3, self)
