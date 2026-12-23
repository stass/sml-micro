(* A receiver keeps the texts of its messages while it fills its heap many
   times over, so collections move what it received. *)

fun wrong (_ : string) = General.unreachable ()

datatype item = Item of string * int option | Last

fun churn (0, l : int list) = List.length l
  | churn (n, l) = churn (n - 1, if n mod 8 = 0 then [] else n :: l)

fun give (0, _) = ignore (Service.send (Services.keeper, Last))
  | give (n, self : int Process.mailbox) =
      (ignore (Service.send (Services.keeper, Item (Int.toString (n * 1001), SOME n)));
       if Process.receive self = 7 then give (n - 1, self)
       else wrong "another answer came")

fun giver ((), self : int Process.mailbox) = give (9, self)

fun held (nil, _) = true
  | held (Item (s, SOME k) :: rest, n) =
      k = n andalso s = Int.toString (n * 1001) andalso held (rest, n + 1)
  | held (_ :: _, _) = false

fun keep (kept, n, self : item Process.mailbox) =
  case Process.receive self of
    Last =>
      if n = 0 andalso held (kept, 1) then ()
      else wrong "a text that was kept has changed"
  | item =>
      (ignore (Service.send (Services.giver, churn (299, [])));
       keep (item :: kept, n - 1, self))

fun keeper ((), self : item Process.mailbox) = keep (nil, 9, self)
