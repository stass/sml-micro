(* base64: the text form of bytes in RFC 4648, written and read back.

   main () runs the benchmark [iterations] times and returns 23807, the
   check value, or the first result that differs from it. One iteration
   writes messages of 1,022, 1,023 and 1,024 bytes as text, reads each text
   back and gives a checksum of the texts and of the bytes read, or ~1 when a
   text is refused. *)

val iterations = 1

val alphabet =
  String.toBytes
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

val pad : u8 = 0wx3d

(* What a byte of a text stands for: 6 bits, or 64 where it is not a
   character of the alphabet. *)
fun meaningOf character =
  let
    fun search i =
      if i = 64 orelse U8.toInt (Bytes.sub (alphabet, i)) = character then
        U8.fromInt i
      else search (i + 1)
  in search 0 end

val meaning = Vector.tabulate (256, meaningOf)

(* The text of message: 4 characters for every 3 bytes, a shorter rest filled
   up with pad characters. *)
fun encode message =
  let
    val text = Array.array ((Bytes.length message + 2) div 3 * 4, pad)
    fun put (i, six) =
      Array.update (text, i, Bytes.sub (alphabet, six))
    fun loop (b, i) =
      case b of
        <<x:u8, y:u8, z:u8, rest:bytes>> =>
          let
            val x = U8.toInt x
            val y = U8.toInt y
            val z = U8.toInt z
          in
            put (i, x div 4);
            put (i + 1, x mod 4 * 16 + y div 16);
            put (i + 2, y mod 16 * 4 + z div 64);
            put (i + 3, z mod 64);
            loop (rest, i + 4)
          end
      | <<x:u8, y:u8>> =>
          let
            val x = U8.toInt x
            val y = U8.toInt y
          in
            put (i, x div 4);
            put (i + 1, x mod 4 * 16 + y div 16);
            put (i + 2, y mod 16 * 4)
          end
      | <<x:u8>> =>
          let val x = U8.toInt x in
            put (i, x div 4);
            put (i + 1, x mod 4 * 16)
          end
      | _ => ()
  in loop (message, 0); text end

(* The bytes a text stands for, or NONE: a text is whole groups of 4
   characters, only the last of them padded, and the bits a padded group has
   no byte for are 0. *)
fun decode text =
  let
    val length = Array.length text
    fun isPad i = Array.sub (text, i) = pad
    val pads =
      if length = 0 orelse not (isPad (length - 1)) then 0
      else if isPad (length - 2) then 2
      else 1
    val bytes = Array.array (length div 4 * 3 - pads, 0w0 : u8)
    fun six i = U8.toInt (Vector.sub (meaning, U8.toInt (Array.sub (text, i))))
    fun put (i, x) = Array.update (bytes, i, U8.fromInt x)
    val whole = if pads = 0 then length else length - 4
    fun groups (i, j) =
      if i = whole then ending (i, j)
      else
        let
          val a = six i
          val b = six (i + 1)
          val c = six (i + 2)
          val d = six (i + 3)
        in
          if a = 64 orelse b = 64 orelse c = 64 orelse d = 64 then NONE
          else
            (put (j, a * 4 + b div 16);
             put (j + 1, b mod 16 * 16 + c div 4);
             put (j + 2, c mod 4 * 64 + d);
             groups (i + 4, j + 3))
        end
    and ending (i, j) =
      if pads = 0 then SOME bytes
      else
        let
          val a = six i
          val b = six (i + 1)
          val c = if pads = 2 then 0 else six (i + 2)
        in
          if a = 64 orelse b = 64 orelse c = 64 then NONE
          else if pads = 2 then
            if b mod 16 <> 0 then NONE
            else (put (j, a * 4 + b div 16); SOME bytes)
          else if c mod 4 <> 0 then NONE
          else
            (put (j, a * 4 + b div 16);
             put (j + 1, b mod 16 * 16 + c div 4);
             SOME bytes)
        end
  in if length mod 4 <> 0 then NONE else groups (0, 0) end

val longest = 1024

(* [longest] bytes: numbers of 32 bits, high byte first, the last number of the
   sequence at the start. *)
fun makeBytes () =
  let
    fun words (n, x : word, made) =
      if n = longest div 4 then Bytes.concatHeap made
      else
        words (n + 1, x * 0w1664525 + 0w1013904223,
          Bytes.buildHeap <<x:u32>> :: made)
  in words (0, 0w1, []) end

fun mix (bytes : u8 array, sum) =
  Array.foldl (fn (x, sum) => (sum * 31 + U8.toInt x) mod 65521) sum bytes

fun benchmark () =
  let
    val message = makeBytes ()
    fun loop (length, sum) =
      if length > longest then sum
      else
        let val text = encode (Bytes.slice (message, 0, length)) in
          case decode text of
            NONE => ~1
          | SOME bytes => loop (length + 1, mix (bytes, mix (text, sum)))
        end
  in loop (longest - 2, 0) end

val check = 23807

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
