(* thermostat: a heater switched by the temperature of a room.

   main () runs the benchmark [iterations] times and returns 2629072, the check
   value, or the first result that differs from it. One iteration runs a day
   of minutes, six readings in each, over a simulated room, and takes a
   checksum of the coldest and the warmest reading, the minutes of heat and
   the times the heater came on. *)

val iterations = 1

val minutes = 1440
val readings = 6
val rest = 8  (* the minutes the heater keeps a state for at least *)

(* Temperatures are in thousandths of a degree. *)
val warm = 21000
val cool = 17000
val slack = 400

fun benchmark () =
  let
    val minute = ref 0
    val room = ref 16000
    val outside = ref 2000
    val heating = ref false
    val since = ref rest
    val coldest = ref 100000
    val warmest = ref ~100000
    val heated = ref 0
    val starts = ref 0
  in
    while !minute < minutes do
      let
        val hour = !minute div 60
        val target = if hour >= 6 andalso hour < 22 then warm else cool
        val reading = ref 0
        val sum = ref 0
      in
        (* The room follows the heater and the air outside; the sensor's error
           goes round with the readings. *)
        while !reading < readings do
          (room := !room + (if !heating then 60 else 0)
                   - (!room - !outside) div 512;
           sum := !sum + !room + (!minute * 7 + !reading * 13) mod 41 - 20;
           reading := !reading + 1);
        let val mean = !sum div readings in
          if mean < !coldest then coldest := mean else ();
          if mean > !warmest then warmest := mean else ();
          if !since < rest then since := !since + 1
          else if !heating andalso mean > target + slack then
            (heating := false; since := 0)
          else if not (!heating) andalso mean < target - slack then
            (heating := true; since := 0; starts := !starts + 1)
          else ()
        end;
        if !heating then heated := !heated + 1 else ();
        outside := !outside + (if hour >= 5 andalso hour < 15 then 15 else ~10);
        minute := !minute + 1
      end;
    ((!coldest * 31 + !warmest) * 31 + !heated) mod 65521 * 100 + !starts
  end

val check = 2629072

fun main () =
  let
    val left = ref iterations
    val result = ref check
  in
    while !left > 0 andalso !result = check do
      (result := benchmark (); left := !left - 1);
    !result
  end
