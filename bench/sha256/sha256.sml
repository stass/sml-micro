(* sha256: the SHA-256 message digest, written from FIPS 180-4.

   main () runs the benchmark [iterations] times and returns ~1882045605, the
   check value, or the first result that differs from it. One iteration
   digests two sample messages, "abc" and one of 56 bytes, and a message of
   1,000 bytes, and gives the exclusive or of the first words of the digests,
   read as a signed number. *)

val iterations = 1

(* The first 32 bits of the fractional parts of the cube roots of the first
   64 primes. *)
val k : word vector = vector
  [0wx428a2f98, 0wx71374491, 0wxb5c0fbcf, 0wxe9b5dba5,
   0wx3956c25b, 0wx59f111f1, 0wx923f82a4, 0wxab1c5ed5,
   0wxd807aa98, 0wx12835b01, 0wx243185be, 0wx550c7dc3,
   0wx72be5d74, 0wx80deb1fe, 0wx9bdc06a7, 0wxc19bf174,
   0wxe49b69c1, 0wxefbe4786, 0wx0fc19dc6, 0wx240ca1cc,
   0wx2de92c6f, 0wx4a7484aa, 0wx5cb0a9dc, 0wx76f988da,
   0wx983e5152, 0wxa831c66d, 0wxb00327c8, 0wxbf597fc7,
   0wxc6e00bf3, 0wxd5a79147, 0wx06ca6351, 0wx14292967,
   0wx27b70a85, 0wx2e1b2138, 0wx4d2c6dfc, 0wx53380d13,
   0wx650a7354, 0wx766a0abb, 0wx81c2c92e, 0wx92722c85,
   0wxa2bfe8a1, 0wxa81a664b, 0wxc24b8b70, 0wxc76c51a3,
   0wxd192e819, 0wxd6990624, 0wxf40e3585, 0wx106aa070,
   0wx19a4c116, 0wx1e376c08, 0wx2748774c, 0wx34b0bcb5,
   0wx391c0cb3, 0wx4ed8aa4a, 0wx5b9cca4f, 0wx682e6ff3,
   0wx748f82ee, 0wx78a5636f, 0wx84c87814, 0wx8cc70208,
   0wx90befffa, 0wxa4506ceb, 0wxbef9a3f7, 0wxc67178f2]

fun rotateRight (x, n) =
  U32.orb (U32.shiftRight (x, n), U32.shiftLeft (x, 0w32 - n))

fun xor3 (x, y, z) = U32.xorb (U32.xorb (x, y), z)

type digest = {a : word, b : word, c : word, d : word,
               e : word, f : word, g : word, h : word}

(* The first 32 bits of the fractional parts of the square roots of the first
   8 primes. *)
val start : digest =
  {a = 0wx6a09e667, b = 0wxbb67ae85, c = 0wx3c6ef372, d = 0wxa54ff53a,
   e = 0wx510e527f, f = 0wx9b05688c, g = 0wx1f83d9ab, h = 0wx5be0cd19}

(* Extends a block's 16 words, the first of the schedule, to its 64. *)
fun extend schedule =
  let
    fun loop t =
      if t = 64 then ()
      else
        let
          fun back n = Array.sub (schedule, t - n)
          val x = back 15
          val y = back 2
          val s0 =
            xor3 (rotateRight (x, 0w7), rotateRight (x, 0w18),
              U32.shiftRight (x, 0w3))
          val s1 =
            xor3 (rotateRight (y, 0w17), rotateRight (y, 0w19),
              U32.shiftRight (y, 0w10))
        in
          Array.update (schedule, t, s1 + back 7 + s0 + back 16);
          loop (t + 1)
        end
  in loop 16 end

(* The digest after a block, from the block's schedule. *)
fun block (schedule, old : digest) : digest =
  let
    fun step (t, now as {a, b, c, d, e, f, g, h} : digest) =
      if t = 64 then now
      else
        let
          val s1 =
            xor3 (rotateRight (e, 0w6), rotateRight (e, 0w11),
              rotateRight (e, 0w25))
          val choice = U32.xorb (U32.andb (e, f), U32.andb (U32.notb e, g))
          val t1 =
            h + s1 + choice + Vector.sub (k, t) + Array.sub (schedule, t)
          val s0 =
            xor3 (rotateRight (a, 0w2), rotateRight (a, 0w13),
              rotateRight (a, 0w22))
          val majority =
            xor3 (U32.andb (a, b), U32.andb (a, c), U32.andb (b, c))
        in
          step (t + 1, {a = t1 + s0 + majority, b = a, c = b, d = c,
                        e = d + t1, f = e, g = f, h = g})
        end
    val new = step (0, old)
  in
    {a = #a old + #a new, b = #b old + #b new,
     c = #c old + #c new, d = #d old + #d new,
     e = #e old + #e new, f = #f old + #f new,
     g = #g old + #g new, h = #h old + #h new}
  end

(* The digest of message: its bytes, then a bit 1, zeros up to 8 bytes before
   a block's end, and the message's length in bits. *)
fun sha256 message =
  let
    val length = Bytes.length message
    val blocks = (length + 8) div 64 + 1
    val schedule = Array.array (64, 0w0)
    fun byte i =
      if i < length then U32.fromInt (U8.toInt (Bytes.sub (message, i)))
      else if i = length then 0wx80
      else 0w0
    fun word i =
      U32.orb (
        U32.orb (U32.shiftLeft (byte i, 0w24),
          U32.shiftLeft (byte (i + 1), 0w16)),
        U32.orb (U32.shiftLeft (byte (i + 2), 0w8), byte (i + 3)))
    fun gather (first, t) =
      if t = 16 then ()
      else
        (Array.update (schedule, t, word (first + 4 * t));
         gather (first, t + 1))
    fun loop (n, digest) =
      if n = blocks then digest
      else
        (gather (64 * n, 0);
         (* The high word stays 0: messages are below 2^28 bytes. *)
         if n = blocks - 1 then
           Array.update (schedule, 15, U32.fromInt (8 * length))
         else ();
         extend schedule;
         loop (n + 1, block (schedule, digest)))
  in loop (0, start) end

val samples =
  ["abc", "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"]

(* 1,000 bytes: 250 numbers of 32 bits, high byte first, the last number of
   the sequence at the start. *)
fun longMessage () =
  let
    fun words (250, _, made) = Bytes.concatHeap made
      | words (n, x : word, made) =
          words (n + 1, x * 0w1664525 + 0w1013904223,
            Bytes.buildHeap <<x:u32>> :: made)
  in words (0, 0w1, []) end

fun benchmark () =
  let
    fun mix (message, sum) = U32.xorb (sum, #a (sha256 message))
    val sum =
      foldl (fn (text, sum) => mix (String.toBytes text, sum)) 0w0 samples
  in Int.fromBits (mix (longMessage (), sum)) end

val check = ~1882045605

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
