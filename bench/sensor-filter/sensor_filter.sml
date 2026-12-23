(* sensor-filter: a running median and a moving average over the samples of
   a noisy sensor.

   main () runs the benchmark [iterations] times and returns 17910, the check
   value, or the first result that differs from it.  One iteration filters
   [samples] samples and takes a checksum of what the filter puts out. *)

val iterations = 1

val samples = 2000

(* The median of the last samples.  recent holds them in turn, the oldest at
   the position oldest, and sorted holds the same samples in order. *)
type median = {recent : int array, oldest : int ref, sorted : int array}

fun newMedian (width, first) : median =
  {recent = Array.array (width, first), oldest = ref 0,
   sorted = Array.array (width, first)}

(* The position after i in an array used as a ring. *)
fun after (i, a) = if i + 1 = Array.length a then 0 else i + 1

(* Takes a sample in place of the oldest and gives the median. *)
fun median ({recent, oldest, sorted} : median, sample) =
  let
    val leaving = Array.sub (recent, !oldest)
    val last = Array.length sorted - 1
    fun position i =
      if Array.sub (sorted, i) = leaving then i else position (i + 1)
    (* sorted has a gap at i, which moves to where the sample belongs. *)
    fun insert i =
      if i > 0 andalso Array.sub (sorted, i - 1) > sample then
        (Array.update (sorted, i, Array.sub (sorted, i - 1)); insert (i - 1))
      else if i < last andalso Array.sub (sorted, i + 1) < sample then
        (Array.update (sorted, i, Array.sub (sorted, i + 1)); insert (i + 1))
      else Array.update (sorted, i, sample)
  in
    Array.update (recent, !oldest, sample);
    oldest := after (!oldest, recent);
    insert (position 0);
    Array.sub (sorted, last div 2)
  end

(* The mean of the last samples, with their sum kept. *)
type average = {window : int array, next : int ref, sum : int ref}

fun newAverage (width, first) : average =
  {window = Array.array (width, first), next = ref 0, sum = ref (width * first)}

fun average ({window, next, sum} : average, sample) =
  let val width = Array.length window in
    sum := !sum - Array.sub (window, !next) + sample;
    Array.update (window, !next, sample);
    next := after (!next, window);
    (!sum + width div 2) div width
  end

(* A sensor of 12 bits: a slow triangle wave, with noise and, now and then, a
   spike.  state is that of the random numbers. *)
fun sensor (state, time) =
  let
    val () = state := (!state * 3877 + 29573) mod 139968
    val random = !state
    val phase = time mod 1000
    val wave = 1000 + 4 * (if phase < 500 then phase else 1000 - phase)
  in
    if random mod 97 = 0 then 4095
    else if random mod 89 = 0 then 0
    else wave + random div 7 mod 64 - 32
  end

fun benchmark () =
  let
    val state = ref 42
    val first = sensor (state, 0)
    val spikes = newMedian (9, first)
    val noise = newAverage (16, first)
    fun filter (time, sum) =
      if time > samples then sum
      else
        let val level = average (noise, median (spikes, sensor (state, time)))
        in filter (time + 1, (sum * 31 + level) mod 65521) end
  in filter (1, 0) end

val check = 17910

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
