(* debounce: the presses of a button that bounces.

   main () runs the benchmark [iterations] times and returns 20081120, the check
   value, or the first result that differs from it. One iteration samples the
   button 4,000 times and gives a checksum of its presses, the long ones among
   them, and the samples it was held for. *)

val iterations = 1

val samples = 4000
val settled = 5  (* the samples a level must last to count *)
val long = 60  (* the samples a press must last to be a long one *)

fun benchmark () =
  let
    val time = ref 0
    val noise = ref 42
    val raw = ref false
    val level = ref false
    val stable = ref 0
    val held = ref 0
    val presses = ref 0
    val longs = ref 0
    val total = ref 0
  in
    while !time < samples do
      (noise := (!noise * 1309 + 13849) mod 65536;
       (* The finger is down for part of each 200 samples; the contact bounces
          for the first 12 samples after it moves. *)
       let
         val phase = !time mod 200
         val down = phase >= 80 andalso phase < 100 + !time div 200 * 5
         val moved = phase >= 80 andalso phase < 92 orelse phase < 12
         val now = if moved then !noise mod 3 = 0 else down
       in
         if now = !raw then stable := !stable + 1 else (raw := now; stable := 0)
       end;
       if !stable >= settled andalso !raw <> !level then
         (level := !raw;
          if !level then (presses := !presses + 1; held := 0)
          else if !held >= long then longs := !longs + 1
          else ())
       else ();
       if !level then (held := !held + 1; total := !total + 1) else ();
       time := !time + 1);
    (!presses * 100 + !longs) * 10000 + !total
  end

val check = 20081120

fun main () =
  let
    val left = ref iterations
    val result = ref check
  in
    while !left > 0 andalso !result = check do
      (result := benchmark (); left := !left - 1);
    !result
  end
