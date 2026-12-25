(* 200 words joined into a line and split again. *)
fun worth word =
  let val word = if String.isSuffix "7" word then String.map Char.toUpper word else word
  in String.size word + Char.ord (String.sub (word, 0)) end

fun main ((), _ : unit Process.mailbox) =
  let
    val words = List.tabulate (200, fn i => "word" ^ Int.toString i)
    val line = String.concatWith "," words
    val parts = String.fields (fn c => c = #",") line
  in
    if List.foldl (fn (word, total) => total + worth word) 0 parts = 24450 then ()
    else General.unreachable ()
  end
