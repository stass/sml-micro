(* crc32: the 32-bit cyclic redundancy check of Ethernet, zip and PNG, by a
   table of 256 words.

   main () runs the benchmark [iterations] times and returns ~155409840, the
   check value, or the first result that differs from it. One iteration fills
   a buffer of 4,096 bytes, checks it whole and then in pieces of 1 to 64
   bytes, and gives the check of the whole, read as a signed number, or 0
   when the pieces give another. *)

val iterations = 1

(* The remainder of a byte: the polynomial's bits stand low bit first. *)
fun entry i =
  let
    fun shift (0, crc) = crc
      | shift (n, crc) =
          let val half = U32.shiftRight (crc, 0w1) in
            shift (n - 1,
              if U32.andb (crc, 0w1) = 0w0 then half
              else U32.xorb (half, 0wxedb88320))
          end
  in shift (8, U32.fromInt i) end

val table = Vector.tabulate (256, entry)

(* The check of some bytes, known by crc, and the bytes from i up to last. *)
fun extend (crc, buffer : u8 array, i, last) =
  let
    fun loop (i, crc) =
      if i = last then U32.notb crc
      else
        let
          val byte = U32.fromInt (U8.toInt (Array.sub (buffer, i)))
          val index = U32.toInt (U32.andb (U32.xorb (crc, byte), 0wxff))
        in
          loop (i + 1,
            U32.xorb (U32.shiftRight (crc, 0w8), Vector.sub (table, index)))
        end
  in loop (i, U32.notb crc) end

val size = 4096

(* Pieces of 1, 2 and so on to 64 bytes, then of 1 again. *)
fun inPieces buffer =
  let
    fun loop (i, piece, crc) =
      if i = size then crc
      else
        let val last = Int.min (i + piece, size) in
          loop (last, piece mod 64 + 1, extend (crc, buffer, i, last))
        end
  in loop (0, 1, 0w0) end

fun fill buffer =
  let
    fun loop (i, x : word) =
      if i = size then ()
      else
        (Array.update (buffer, i,
           U8.truncate (U32.toLarge (U32.shiftRight (x, 0w24))));
         loop (i + 1, x * 0w1664525 + 0w1013904223))
  in loop (0, 0w1) end

fun benchmark () =
  let
    val buffer = Array.array (size, 0w0)
    val () = fill buffer
    val whole = extend (0w0, buffer, 0, size)
  in if inPieces buffer = whole then Int.fromBits whole else 0 end

val check = ~155409840

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
