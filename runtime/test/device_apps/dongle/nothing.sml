(* A program that lights its LED and ends. *)

fun main ({led : Pin.output}, _) = Pin.set (led, true)
