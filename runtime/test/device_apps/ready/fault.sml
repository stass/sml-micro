(* A program that faults at once, at every start. *)

datatype msg = Nothing

fun quotient (a, b) = a div b

fun main ((), self : msg Process.mailbox) = ignore (quotient (1, 0))
