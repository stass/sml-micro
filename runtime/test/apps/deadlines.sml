(* A client waits for the answers of a server until an instant: for one that
   comes, for one that comes only after the client has given up, and for one
   that never comes.  The server answers late because the client asks it to
   once it has given up, so what each wait finds hangs on no clock's speed. *)

fun wrong (_ : string) = General.unreachable ()

type answer = int * int * string

datatype request =
    Ask of int * answer Process.pid
  | Hold of int * answer Process.pid
  | Release
  | Ignore
  | Stop

fun answer (n, client : answer Process.pid) =
  case Process.send (client, (n, n + n, "answer " ^ Int.toString n)) of
    Ok () => ()
  | Err _ => wrong "the client did not take the answer"

fun serve (held, self : request Process.mailbox) =
  case Process.receive self of
    Ask asked => (answer asked; serve (held, self))
  | Hold asked => serve (SOME asked, self)
  | Release =>
      (case held of
         SOME asked => (answer asked; serve (NONE, self))
       | NONE => wrong "nothing was held")
  | Ignore => serve (held, self)
  | Stop => ()

fun server ((), self : request Process.mailbox) = serve (NONE, self)

fun ask request =
  case Service.send (Services.server, request) of
    Ok () => ()
  | Err _ => wrong "the server did not take the request"

fun within milliseconds = Time.deadline (Time.fromMilliseconds milliseconds)

(* The longest wait, which an answer always ends. *)
val patience = 60000

fun expect (n, limit, self : answer Process.mailbox) =
  case Process.receiveBy (self, limit) of
    SOME (m, twice, text) =>
      if m = n andalso twice = n + n andalso text = "answer " ^ Int.toString n then ()
      else wrong "another answer came"
  | NONE => wrong "no answer came"

fun nothing (limit, self : answer Process.mailbox) =
  case Process.receiveBy (self, limit) of
    NONE => if Time.reached limit then () else wrong "it gave up early"
  | SOME _ => wrong "an answer came"

fun rounds (0, _) = ask Stop
  | rounds (n, self : answer Process.mailbox) =
      let
        val me = Process.self self
        val short = within 2
      in
        ask (Ask (n, me));
        expect (n, within patience, self);
        ask Ignore;
        nothing (short, self);
        ask (Hold (n + 1, me));
        nothing (within 2, self);
        ask Release;
        expect (n + 1, within patience, self);
        (* What waits is taken after its time too. *)
        answer (n + 2, me);
        expect (n + 2, short, self);
        rounds (n - 1, self)
      end

fun client ((), self : answer Process.mailbox) = rounds (3, self)
