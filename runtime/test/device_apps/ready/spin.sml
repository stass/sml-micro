(* A program that never yields and never ends. *)

datatype msg = Nothing

fun spin n = spin (if n = 0 then 1000 else n - 1)

fun main ((), self : msg Process.mailbox) : unit = spin 0
