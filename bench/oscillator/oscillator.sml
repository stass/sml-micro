(* oscillator: a tone from a table of one wave, with a harmonic added to it.

   main () runs the benchmark [iterations] times and returns 1433752, the
   check value, or the first result that differs from it. One iteration makes
   4 buffers of 512 samples one after the other, each of a tone of 440 Hz and
   its third harmonic at 0.3 of the strength, and gives the sum of the
   samples' absolute values in thousandths. *)

val iterations = 1

val rate = 48000.0
val samples = 512
val buffers = 4

(* One wave of the sine in waveSize steps, and its first value again. *)
val waveSize = 256
val wave = Vector.tabulate (waveSize + 1, fn i =>
  Math.sin (6.283185307179586 * Real.fromInt i / Real.fromInt waveSize))

(* An oscillator: how many steps of the wave a sample moves on, its strength,
   and where in the wave its next sample is. *)
type oscillator = {step : real, strength : real, position : real ref}

fun oscillator (frequency, strength) : oscillator =
  {step = frequency * Real.fromInt waveSize / rate, strength = strength,
   position = ref 0.0}

(* Adds the next samples of an oscillator to buffer; between two steps of the
   wave the value is on the line that joins them. *)
fun addTo (buffer, {step, strength, position} : oscillator) =
  let
    val turn = Real.fromInt waveSize
    fun loop (i, place) =
      if i = Array.length buffer then position := place
      else
        let
          val left = Real.trunc place
          val a = Vector.sub (wave, left)
          val b = Vector.sub (wave, left + 1)
          val value = a + (b - a) * (place - Real.fromInt left)
          val next = place + step
        in
          Array.update (buffer, i, Array.sub (buffer, i) + strength * value);
          loop (i + 1, if next >= turn then next - turn else next)
        end
  in loop (0, !position) end

fun benchmark () =
  let
    val tone = oscillator (440.0, 1.0)
    val harmonic = oscillator (3.0 * 440.0, 0.3)
    val buffer = Array.array (samples, 0.0)
    fun loop (n, sum) =
      if n = buffers then Real.trunc (sum * 1000.0)
      else
        (Array.modify (fn _ => 0.0) buffer;
         addTo (buffer, tone);
         addTo (buffer, harmonic);
         loop (n + 1, Array.foldl (fn (x, sum) => sum + abs x) sum buffer))
  in loop (0, 0.0) end

val check = 1433752

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
