(* stepper: the moves of a stepper motor that speeds up and slows down.

   main () runs the benchmark [iterations] times and returns 16766, the check
   value, or the first result that differs from it. One iteration makes 40
   moves of up to 200 steps each and takes a checksum of the time of each and
   of the coils left on. *)

val iterations = 1

val moves = 40
val slowest = 2000  (* microseconds between two steps, at rest *)
val fastest = 300
val change = 45  (* how much sooner each step comes while it speeds up *)

(* Moves the motor from one position to another; gives the time it took and the
   coils that are on at its end, one bit for each. *)
fun move (from, to) =
  let
    val forward = to >= from
    val steps = if forward then to - from else from - to
    val position = ref from
    val left = ref steps
    val speeding = ref 0
    val delay = ref slowest
    val time = ref 0
    val coils = ref 0
  in
    while !left > 0 do
      (position := (if forward then !position + 1 else !position - 1);
       coils :=
         (case !position mod 4 of 0 => 9 | 1 => 3 | 2 => 6 | _ => 12);
       time := !time + !delay;
       left := !left - 1;
       (* It slows down over as many steps as it took to speed up. *)
       if !left <= !speeding then
         (if !delay < slowest then delay := !delay + change else ())
       else if !delay - change >= fastest then
         (delay := !delay - change; speeding := !speeding + 1)
       else ());
    (!time, !coils)
  end

fun benchmark () =
  let
    val made = ref 0
    val position = ref 0
    val sum = ref 0
  in
    while !made < moves do
      let
        val target = !made * 7919 mod 200
        val (time, coils) = move (!position, target)
      in
        sum := (!sum * 31 + time + coils) mod 65521;
        position := target;
        made := !made + 1
      end;
    !sum
  end

val check = 16766

fun main () =
  let
    val left = ref iterations
    val result = ref check
  in
    while !left > 0 andalso !result = check do
      (result := benchmark (); left := !left - 1);
    !result
  end
