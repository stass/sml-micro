(* Bytes and texts taken apart and put together: fields of a line, numbers
   written and read, and a sum over the bytes of a value. *)
fun line (name, n) = String.concatWith "=" [name, Int.toString n]

fun value_of field =
  case String.tokens (fn c => c = #"=") field of
    [_, text] => Int.fromString text
  | _ => NONE

fun total fields =
  foldl (fn (field, sum) => sum + Option.getOpt (value_of field, 0)) 0 fields

fun checksum b = Bytes.foldl (fn (byte, sum) => (sum * 31 + U8.toInt byte) mod 65521) 0 b

fun main () =
  let
    val text = String.concatWith ";" (map line [("speed", 120), ("drift", ~45), ("least", ~2147483648 + 5)])
  in
    (size text, total (String.fields (fn c => c = #";") text) = ~2147483568,
     checksum (String.toBytes text), String.isSuffix "643" text)
  end
