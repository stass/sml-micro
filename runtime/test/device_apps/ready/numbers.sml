(* A list of 1,000 numbers, all alive at once: 12,000 bytes of heap. *)
fun main ((), _ : unit Process.mailbox) =
  let val numbers = List.tabulate (1000, fn i => i * 7919 mod 1009)
  in
    if List.foldl (fn (n, total) => total + n) 0 numbers = 504678 then ()
    else General.unreachable ()
  end
