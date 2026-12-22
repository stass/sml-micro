(* md5: the MD5 message digest, written from the description in RFC 1321.

   main () runs the benchmark [iterations] times and returns 1125158077, the
   check value, or the first result that differs from it. One iteration
   digests a message of 1,000 bytes and gives the first word of the digest,
   read as a signed number. *)

val iterations = 1

(* The additive constants, K[i] = floor (2^32 * abs (sin (i + 1))). *)
val k : word vector = vector
  [0wxd76aa478, 0wxe8c7b756, 0wx242070db, 0wxc1bdceee,
   0wxf57c0faf, 0wx4787c62a, 0wxa8304613, 0wxfd469501,
   0wx698098d8, 0wx8b44f7af, 0wxffff5bb1, 0wx895cd7be,
   0wx6b901122, 0wxfd987193, 0wxa679438e, 0wx49b40821,
   0wxf61e2562, 0wxc040b340, 0wx265e5a51, 0wxe9b6c7aa,
   0wxd62f105d, 0wx02441453, 0wxd8a1e681, 0wxe7d3fbc8,
   0wx21e1cde6, 0wxc33707d6, 0wxf4d50d87, 0wx455a14ed,
   0wxa9e3e905, 0wxfcefa3f8, 0wx676f02d9, 0wx8d2a4c8a,
   0wxfffa3942, 0wx8771f681, 0wx6d9d6122, 0wxfde5380c,
   0wxa4beea44, 0wx4bdecfa9, 0wxf6bb4b60, 0wxbebfbc70,
   0wx289b7ec6, 0wxeaa127fa, 0wxd4ef3085, 0wx04881d05,
   0wxd9d4d039, 0wxe6db99e5, 0wx1fa27cf8, 0wxc4ac5665,
   0wxf4292244, 0wx432aff97, 0wxab9423a7, 0wxfc93a039,
   0wx655b59c3, 0wx8f0ccc92, 0wxffeff47d, 0wx85845dd1,
   0wx6fa87e4f, 0wxfe2ce6e0, 0wxa3014314, 0wx4e0811a1,
   0wxf7537e82, 0wxbd3af235, 0wx2ad7d2bb, 0wxeb86d391]

(* How far a step rotates, by its round and its place among four. *)
val rotations : word vector = vector
  [0w7, 0w12, 0w17, 0w22,
   0w5, 0w9, 0w14, 0w20,
   0w4, 0w11, 0w16, 0w23,
   0w6, 0w10, 0w15, 0w21]

fun rotateLeft (x, n) =
  U32.orb (U32.shiftLeft (x, n), U32.shiftRight (x, 0w32 - n))

type digest = {a : word, b : word, c : word, d : word}

val start : digest =
  {a = 0wx67452301, b = 0wxefcdab89, c = 0wx98badcfe, d = 0wx10325476}

(* The digest after a block of 16 words. *)
fun block (words, {a = a0, b = b0, c = c0, d = d0} : digest) : digest =
  let
    fun step (i, a, b, c, d) =
      if i = 64 then {a = a0 + a, b = b0 + b, c = c0 + c, d = d0 + d}
      else
        let
          val round = i div 16
          val (mixed, g) =
            case round of
              0 => (U32.orb (U32.andb (b, c), U32.andb (U32.notb b, d)), i)
            | 1 =>
                (U32.orb (U32.andb (b, d), U32.andb (c, U32.notb d)),
                 (5 * i + 1) mod 16)
            | 2 => (U32.xorb (U32.xorb (b, c), d), (3 * i + 5) mod 16)
            | _ => (U32.xorb (c, U32.orb (b, U32.notb d)), 7 * i mod 16)
          val sum = a + mixed + Vector.sub (k, i) + Array.sub (words, g)
          val n = Vector.sub (rotations, 4 * round + i mod 4)
        in step (i + 1, d, b + rotateLeft (sum, n), b, c) end
  in step (0, a0, b0, c0, d0) end

(* The digest of bytes: the message, then a bit 1, zeros up to 8 bytes
   before a block's end, and the message's length in bits. *)
fun md5 (bytes : u8 array) =
  let
    val length = Array.length bytes
    val blocks = (length + 8) div 64 + 1
    val words = Array.array (16, 0w0)
    fun byte i =
      if i < length then U8.toInt (Array.sub (bytes, i))
      else if i = length then 128
      else 0
    fun shifted (i, n) = U32.shiftLeft (U32.fromInt (byte i), n)
    fun word i =
      U32.orb (U32.orb (shifted (i, 0w0), shifted (i + 1, 0w8)),
        U32.orb (shifted (i + 2, 0w16), shifted (i + 3, 0w24)))
    fun gather n = Array.modifyi (fn (i, _) => word (64 * n + 4 * i)) words
    fun loop (n, digest) =
      if n = blocks then digest
      else
        (gather n;
         (* The high word stays 0: messages are below 2^28 bytes. *)
         if n = blocks - 1 then
           Array.update (words, 14, U32.fromInt (8 * length))
         else ();
         loop (n + 1, block (words, digest)))
  in loop (0, start) end

fun benchmark () =
  let
    val message =
      Array.tabulate (1000, fn i =>
        U8.truncate (U32.toLarge (U32.fromInt (i * 7 + i div 256))))
  in Int.fromBits (#a (md5 message)) end

val check = 1125158077

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
