(* nsieve-bits: the sieve of Eratosthenes over the bits of an array of words.

   main () runs the benchmark [iterations] times and returns 4203, the check
   value, or the first result that differs from it. One iteration counts the
   primes below 40,000. *)

val iterations = 1

val size = 40000

fun bit i = U32.shiftLeft (0w1, U32.fromInt (i mod 32))

(* The number of primes below size: bit i of flags is 1 while no divisor of i
   is known.  A multiple of i below its square has a smaller divisor. *)
fun sieve flags =
  let
    fun clear (k, i) =
      if k >= size then ()
      else
        let
          val word = k div 32
          val left = U32.andb (Array.sub (flags, word), U32.notb (bit k))
        in Array.update (flags, word, left); clear (k + i, i) end
    fun loop (i, primeCount) =
      if i = size then primeCount
      else if U32.andb (Array.sub (flags, i div 32), bit i) = 0w0 then
        loop (i + 1, primeCount)
      else (clear (i * i, i); loop (i + 1, primeCount + 1))
  in loop (2, 0) end

fun benchmark () = sieve (Array.array ((size + 31) div 32, 0wxffffffff))

val check = 4203

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
