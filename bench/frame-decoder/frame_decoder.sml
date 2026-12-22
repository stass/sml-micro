(* frame-decoder: a decoder of serial frames, fed one byte at a time.

   main () runs the benchmark [iterations] times and returns 40603, the check
   value, or the first result that differs from it. One iteration builds a
   line of 13 frames, decodes it 10 times and takes a checksum of the events
   and of the frames. *)

val iterations = 1

(* The framing of RFC 1662: a frame ends in its 16-bit check sequence, low
   byte first, and stands between flag bytes; a flag or an escape inside it
   is sent as an escape and the byte with bit 5 changed. *)

val flag : u8 = 0wx7E
val escape : u8 = 0wx7D

fun crcEntry i =
  let
    fun shift (0, crc) = crc
      | shift (n, crc) =
          let val half = U16.shiftRight (crc, 0w1) in
            shift (n - 1,
              if U16.andb (crc, 0w1) = 0w0 then half
              else U16.xorb (half, 0wx8408))
          end
  in shift (8, U16.fromInt i) end

val crcTable = Vector.tabulate (256, crcEntry)

fun crcByte (crc, byte) =
  U16.xorb
    (U16.shiftRight (crc, 0w8),
     Vector.sub (crcTable,
       U8.toInt (U8.xorb (U8.truncate (U16.toLarge crc), byte))))

(* The check sequence before its first byte, and after the last byte of a
   frame with its own check sequence. *)
val crcStart : u16 = 0wxFFFF
val crcGood : u16 = 0wxF0B8

datatype state =
    Hunting   (* no flag seen since the last error *)
  | Inside
  | Escaped   (* the byte before was an escape *)

datatype event = Quiet | Frame of int | BadCheck | TooLong | Aborted

(* A decoder: where it stands, and the bytes and check sequence of the frame
   it is in. *)
type decoder =
  {state : state ref, crc : u16 ref, length : int ref, bytes : u8 array}

fun newDecoder limit : decoder =
  {state = ref Hunting, crc = ref crcStart, length = ref 0,
   bytes = Array.array (limit, 0w0)}

fun restart ({state, crc, length, ...} : decoder, next) =
  (state := next; crc := crcStart; length := 0)

fun store (d as {state, crc, length, bytes} : decoder, byte) =
  if !length = Array.length bytes then (restart (d, Hunting); TooLong)
  else
    (Array.update (bytes, !length, byte);
     length := !length + 1;
     crc := crcByte (!crc, byte);
     state := Inside;
     Quiet)

(* What ends at a flag. *)
fun ending ({state, crc, length, ...} : decoder) =
  case !state of
    Hunting => Quiet
  | Escaped => Aborted
  | Inside =>
      if !length = 0 then Quiet
      else if !length > 2 andalso !crc = crcGood then Frame (!length - 2)
      else BadCheck

(* Takes one byte of the line.  Frame n says that the first n bytes of the
   decoder's buffer are a frame, until the next byte. *)
fun feed (d : decoder, byte) =
  if byte = flag then
    let val event = ending d in restart (d, Inside); event end
  else
    case !(#state d) of
      Hunting => Quiet
    | Escaped => store (d, U8.xorb (byte, 0wx20))
    | Inside =>
        if byte = escape then (#state d := Escaped; Quiet) else store (d, byte)

(* The functions that write to a line take the position to write at and
   give the one after what they wrote. *)

fun put (line, pos, byte) = (Array.update (line, pos, byte); pos + 1)

fun putEscaped (line, pos, byte) =
  if byte = flag orelse byte = escape then
    put (line, put (line, pos, escape), U8.xorb (byte, 0wx20))
  else put (line, pos, byte)

fun lowByte x = U8.truncate (U32.toLarge (U32.fromInt x))

fun putFrame (line, pos, seed, length) =
  let
    fun payload (i, pos, crc) =
      if i = length then (pos, crc)
      else
        let val byte = lowByte (seed * 37 + i * 11) in
          payload (i + 1, putEscaped (line, pos, byte), crcByte (crc, byte))
        end
    val (pos, crc) = payload (0, put (line, pos, flag), crcStart)
    val check = U16.toLarge (U16.notb crc)
    val pos = putEscaped (line, pos, U8.truncate check)
    val pos = putEscaped (line, pos, U8.truncate (U64.shiftRight (check, 0w8)))
  in put (line, pos, flag) end

(* A line with frames of several lengths; one is damaged and one is
   longer than the decoder takes.  Before the last stands the start of a
   frame broken off by an abort. *)
fun makeLine line =
  let
    fun frames (seed, pos) =
      if seed = 10 then pos
      else frames (seed + 1, putFrame (line, pos, seed, 16 + seed * 7))
    val pos = frames (0, 0)
    val damaged = pos + 5
    val pos = putFrame (line, pos, 10, 40)
    val () =
      Array.update (line, damaged, U8.xorb (Array.sub (line, damaged), 0w1))
    val pos = putFrame (line, pos, 11, 100)
    val pos = put (line, put (line, put (line, pos, 0w1), escape), flag)
  in putFrame (line, pos, 12, 64) end

(* Builds the line and decodes it 10 times; the answer is a checksum of the
   events and of the frames' bytes. *)
fun benchmark () =
  let
    val line = Array.array (1000, 0w0)
    val length = makeLine line
    val decoder = newDecoder 90
    fun mix (sum, x) = (sum * 31 + x) mod 65521
    fun addFrame (i, n, sum) =
      if i = n then sum
      else
        addFrame (i + 1, n, mix (sum, U8.toInt (Array.sub (#bytes decoder, i))))
    fun decode (i, sum) =
      if i = length then sum
      else
        decode (i + 1,
          case feed (decoder, Array.sub (line, i)) of
            Quiet => sum
          | Frame n => addFrame (0, n, mix (sum, 1))
          | BadCheck => mix (sum, 2)
          | TooLong => mix (sum, 3)
          | Aborted => mix (sum, 4))
    fun repeat (0, sum) = sum
      | repeat (n, sum) = repeat (n - 1, decode (0, sum))
  in repeat (10, 0) end

val check = 40603

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
