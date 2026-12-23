(* Service: the names by which the processes of an app find each other.  A
   `'a service` names the one process of a class that the manifest starts with
   `start = 1`, whose messages have the type `'a`.  It outlives that process:
   where the class restarts it, the service names the one started then.  The
   build makes one for each such class, `Services.NAME` for the class NAME, of
   the message type of the mailbox that the class's entry takes; nothing else
   makes one.

   `send (service, message)` is `Process.send` to the process that the service
   names now, with the same errors.

   `whereis service` is the address of that process, or `NONE` while no process
   of the service is live, as between its end and its restart.  The process
   found may end before a message sent to its address arrives there, and that
   send is then `Err Closed`; to reach whichever process the service has, send
   to the service. *)

structure Service = struct
  open Primitive.Service

  val send = Primitive.serviceSend
  val whereis = Primitive.serviceWhereis
end
