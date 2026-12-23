(* aes: the block cipher AES, written from FIPS 197, with one table of words
   for each direction.

   main () runs the benchmark [iterations] times and returns 293358924, the
   check value, or the first result that differs from it. One iteration, for
   each of the standard's three sample keys, of 128, 192 and 256 bits, expands
   the key, encrypts the sample block 8 times over and decrypts it as often.
   It gives the exclusive or of the first words of the three ciphertexts, read
   as a signed number, or 0 when a block does not come back. *)

val iterations = 1

(* A byte is a polynomial over the field of two elements, in the low 8 bits
   of a word; products are taken modulo x^8 + x^4 + x^3 + x + 1. *)
fun double x =
  let val y = U32.shiftLeft (x, 0w1)
  in if x < 0wx80 then y else U32.xorb (y, 0wx11b) end

fun times (x, y) =
  let
    fun loop (_, 0w0, product) = product
      | loop (x, y, product) =
          loop (double x, U32.shiftRight (y, 0w1),
            if U32.andb (y, 0w1) = 0w0 then product
            else U32.xorb (product, x))
  in loop (x, y, 0w0) end

(* x to the power 254: the inverse of x, and 0 for 0. *)
fun inverse x =
  let
    fun loop (0, _, product) = product
      | loop (n, power, product) =
          let val power = times (power, power)
          in loop (n - 1, power, times (product, power)) end
  in loop (7, x, 0w1) end

fun substitute i =
  let
    fun spread (0, _, sum) = sum
      | spread (n, x, sum) =
          let val x = U32.shiftLeft (x, 0w1)
          in spread (n - 1, x, U32.xorb (sum, x)) end
    val x = inverse (U32.fromInt i)
    val sum = spread (4, x, x)
    val folded = U32.andb (U32.xorb (sum, U32.shiftRight (sum, 0w8)), 0wxff)
  in U32.xorb (folded, 0wx63) end

val box = Vector.tabulate (256, substitute)

fun unsubstitute i =
  let
    fun search x =
      if Vector.sub (box, x) = U32.fromInt i then U32.fromInt x
      else search (x + 1)
  in search 0 end

val inverseBox = Vector.tabulate (256, unsubstitute)

(* The word of four bytes, the first in the high byte. *)
fun word (w, x, y, z) =
  U32.orb (
    U32.orb (U32.shiftLeft (w, 0w24), U32.shiftLeft (x, 0w16)),
    U32.orb (U32.shiftLeft (y, 0w8), z))

(* What a byte adds to a column of the state in a round: the byte substituted,
   times the first column of the matrix that mixes columns.  The matrix's
   other columns are the first one rotated. *)
val table = Vector.tabulate (256, fn i =>
  let val s = Vector.sub (box, i)
  in word (double s, s, s, U32.xorb (double s, s)) end)

val inverseTable = Vector.tabulate (256, fn i =>
  let val s = Vector.sub (inverseBox, i)
  in
    word (times (s, 0w14), times (s, 0w9), times (s, 0w13), times (s, 0w11))
  end)

fun look (entries : word vector, x, shift) =
  Vector.sub (entries, U32.toInt (U32.andb (U32.shiftRight (x, shift), 0wxff)))

fun rotateRight (x, n) =
  U32.orb (U32.shiftRight (x, n), U32.shiftLeft (x, 0w32 - n))

(* The column made of byte 0 of w, 1 of x, 2 of y and 3 of z. *)
fun mix (table, w, x, y, z) =
  U32.xorb (
    U32.xorb (look (table, w, 0w24), rotateRight (look (table, x, 0w16), 0w8)),
    U32.xorb (rotateRight (look (table, y, 0w8), 0w16),
      rotateRight (look (table, z, 0w0), 0w24)))

(* The same without mixing, for the last round. *)
fun gather (box, w, x, y, z) =
  word (look (box, w, 0w24), look (box, x, 0w16), look (box, y, 0w8),
    look (box, z, 0w0))

fun substituteWord x = gather (box, x, x, x, x)

(* A direction of the cipher: its tables and 4 words of key for each round
   and one more.  Decryption takes the bytes of a column from the columns
   before it where encryption takes them from the columns after it, so it is
   the same computation on the columns in the order 0, 3, 2, 1. *)
type direction = {table : word vector, box : word vector, keys : word array}

fun crypt ({table, box, keys} : direction, (a, b, c, d)) =
  let
    val last = Array.length keys - 4
    fun key (i, x) = U32.xorb (Array.sub (keys, i), x)
    fun rounds (i, a, b, c, d) =
      if i = last then
        (key (i, gather (box, a, b, c, d)),
         key (i + 1, gather (box, b, c, d, a)),
         key (i + 2, gather (box, c, d, a, b)),
         key (i + 3, gather (box, d, a, b, c)))
      else
        rounds (i + 4,
          key (i, mix (table, a, b, c, d)),
          key (i + 1, mix (table, b, c, d, a)),
          key (i + 2, mix (table, c, d, a, b)),
          key (i + 3, mix (table, d, a, b, c)))
  in rounds (4, key (0, a), key (1, b), key (2, c), key (3, d)) end

(* The words of key for encryption, from a key of size words, 4, 6 or 8, the
   first of key. *)
fun expand (key, size) =
  let
    val keys = Array.array (4 * (size + 7), 0w0)
    fun loop (i, constant) =
      if i = Array.length keys then ()
      else if i < size then
        (Array.update (keys, i, Vector.sub (key, i)); loop (i + 1, constant))
      else
        let
          val previous = Array.sub (keys, i - 1)
          val (x, constant) =
            if i mod size = 0 then
              (U32.xorb (rotateRight (substituteWord previous, 0w24),
                 U32.shiftLeft (constant, 0w24)),
               double constant)
            else if size = 8 andalso i mod 8 = 4 then
              (substituteWord previous, constant)
            else (previous, constant)
        in
          Array.update (keys, i, U32.xorb (Array.sub (keys, i - size), x));
          loop (i + 1, constant)
        end
  in loop (0, 0w1); keys end

(* The words of key for decryption: the rounds in reverse, the columns of a
   round in the order 0, 3, 2, 1, and all but the first and the last round
   unmixed. *)
fun invert keys =
  let
    val size = Array.length keys
    fun unmix x =
      let val s = substituteWord x in mix (inverseTable, s, s, s, s) end
    fun word i =
      let
        val x = Array.sub (keys, size - 4 - i div 4 * 4 + (4 - i mod 4) mod 4)
      in if i < 4 orelse i >= size - 4 then x else unmix x end
  in Array.tabulate (size, word) end

fun repeat (0, _, block) = block
  | repeat (n, direction, block) =
      repeat (n - 1, direction, crypt (direction, block))

(* The standard's sample block, and its samples' longest key; the shorter
   ones are the start of it. *)
val sample : word * word * word * word =
  (0wx00112233, 0wx44556677, 0wx8899aabb, 0wxccddeeff)

val longestKey : word vector = vector
  [0wx00010203, 0wx04050607, 0wx08090a0b, 0wx0c0d0e0f,
   0wx10111213, 0wx14151617, 0wx18191a1b, 0wx1c1d1e1f]

(* The first word of the sample encrypted 8 times over with the key's first
   size words, or NONE when decryption does not give the sample again. *)
fun firstWord size =
  let
    val keys = expand (longestKey, size)
    val forward = {table = table, box = box, keys = keys}
    val (a, b, c, d) = repeat (8, forward, sample)
    val inverse = {table = inverseTable, box = inverseBox, keys = invert keys}
    val (a', d', c', b') = repeat (8, inverse, (a, d, c, b))
    val (w, x, y, z) = sample
  in
    if a' = w andalso b' = x andalso c' = y andalso d' = z then SOME a
    else NONE
  end

fun benchmark () =
  let
    fun loop (size, sum) =
      if size > 8 then Int.fromBits sum
      else
        case firstWord size of
          NONE => 0
        | SOME a => loop (size + 2, U32.xorb (sum, a))
  in loop (4, 0w0) end

val check = 293358924

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
