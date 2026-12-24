(* A device whose calls have every sort of answer: a status with a scalar, or with
   what an error's case carries, two scalars, one of two words, and none.  Its
   driver leaves bits above a narrow scalar, which the program must not see. *)

datatype msg = Never

fun wrong (_ : string) = General.unreachable ()

fun asked (probe, channel, fresh) =
  case Probe.read (probe, channel, fresh) of
    Ok n => I8.toInt n
  | Err Probe.Read.Busy => 1000
  | Err (Probe.Read.Lost n) => 2000 + U8.toInt n

fun main ({probe : Probe.device, led : Pin.output}, _ : msg Process.mailbox) =
  ( if asked (probe, 0w7, true) = ~7 then () else wrong "the reading"
  ; if asked (probe, 0w8, false) = 1000 then () else wrong "the busy channel"
  ; if asked (probe, 0w9, false) = 2005 then () else wrong "the lost readings"
  ; if Probe.wide (probe, 0wx1122334455667788) = 0wx1122334455667789 then ()
    else wrong "the wide scalar"
  ; case Probe.ready probe of
      (true, 0w3) => ()
    | _ => wrong "the two scalars"
  ; if Probe.wide (probe, 0wxFFFFFFFFFFFFFFFE) = 0wxFFFFFFFFFFFFFFFF then ()
    else wrong "the greatest scalar"
  ; Probe.drop probe
  ; Probe.stringEqual probe
  ; Pin.set (led, true) )
