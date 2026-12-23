(* A service is looked up, its address compared and sent to; once its process
   has returned, a send by address and one by service are both closed and a
   look-up finds nothing. *)

fun wrong (_ : string) = General.unreachable ()

datatype word = Here of int Process.pid | Sum of int

fun worker ((), self : int Process.mailbox) =
  let
    val me = Process.self self
    val _ = Service.send (Services.finder, Here me)
    val first = Process.receive self
    val second = Process.receive self
  in
    case Service.send (Services.finder, Sum (first * 100 + second)) of
      Ok () => ()
    | Err _ => wrong "the finder did not take the sum"
  end

fun until_closed (p : int Process.pid) =
  case Process.send (p, 9) of
    Err Process.Closed => ()
  | _ => until_closed p

fun finder ((), self : word Process.mailbox) =
  case Process.receive self of
    Sum _ => wrong "a sum came before the address"
  | Here p =>
      (case Service.whereis Services.worker of
         NONE => wrong "a live service was not found"
       | SOME q => if q = p then () else wrong "a service has another address";
       ignore (Process.send (p, 7));
       ignore (Service.send (Services.worker, 5));
       case Process.receive self of
         Sum 705 => ()
       | _ => wrong "the two numbers came otherwise";
       until_closed p;
       case Service.send (Services.worker, 1) of
         Err Process.Closed => ()
       | _ => wrong "a send to an ended service was not closed";
       case Service.whereis Services.worker of
         NONE => ()
       | SOME _ => wrong "an ended service was found")
