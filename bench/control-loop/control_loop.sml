(* control-loop: the speed and current controllers of a motor, over a
   simulated motor.

   main () runs the benchmark [iterations] times and returns 48040, the check
   value, or the first result that differs from it. One iteration runs 2,000
   ticks and takes a checksum of the speed at each. *)

val iterations = 1

(* Quantities are fixed-point numbers with 16 fraction bits. *)
val one = 65536

fun mul (a, b) =
  Int.fromLarge (Int.toLarge a * Int.toLarge b div Int.toLarge one)

fun clamp (low, high, x) = Int.max (low, Int.min (high, x))

(* A proportional-integral controller with its output limited to
   [~limit, limit].  The answer is the output and the next integral, which
   stops growing while the output is at its limit (anti-windup). *)
type gains = {kp : int, ki : int, limit : int}

fun control ({kp, ki, limit} : gains) (error, integral) =
  let
    val next = integral + mul (ki, error)
    val wanted = mul (kp, error) + next
    val output = clamp (~limit, limit, wanted)
  in (output, if output = wanted then next else integral) end

val speedGains = {kp = 2 * one, ki = one div 64, limit = 4 * one}
val currentGains = {kp = one, ki = one div 8, limit = 8 * one}

(* The motor, one tick of a millisecond: its winding's current follows the
   voltage left after resistance and back EMF, and its shaft's speed the
   torque left after friction and load. *)
type motor = {current : int, speed : int}

fun motorTick ({current, speed} : motor, voltage, load) : motor =
  let
    val drop = mul (current, one div 2) + mul (speed, one div 20)
    val torque = mul (current, one div 5) - mul (speed, one div 500) - load
  in
    {current = current + mul (voltage - drop, one div 4),
     speed = speed + mul (torque, one div 2)}
  end

(* The target speed at a tick: a ramp up, a hold, a ramp down through zero
   and a hold in reverse. *)
fun target tick =
  if tick < 400 then one div 4 * tick
  else if tick < 1000 then 100 * one
  else if tick < 1600 then 100 * one - (tick - 1000) * (one div 4)
  else ~50 * one

fun load tick = if tick >= 600 andalso tick < 800 then one div 2 else 0

type state =
  {motor : motor, measured : int, currentTarget : int,
   speedIntegral : int, currentIntegral : int}

(* One tick: the speed is filtered, the speed loop runs every tenth tick and
   sets the current loop's target, and the current loop sets the voltage. *)
fun step (tick, {motor, measured, currentTarget, speedIntegral,
                 currentIntegral} : state) : state =
  let
    val measured = measured + (#speed motor - measured) div 4
    val (currentTarget, speedIntegral) =
      if tick mod 10 = 0 then
        control speedGains (target tick - measured, speedIntegral)
      else (currentTarget, speedIntegral)
    val (voltage, currentIntegral) =
      control currentGains (currentTarget - #current motor, currentIntegral)
  in
    {motor = motorTick (motor, voltage, load tick), measured = measured,
     currentTarget = currentTarget, speedIntegral = speedIntegral,
     currentIntegral = currentIntegral}
  end

val atRest : state =
  {motor = {current = 0, speed = 0}, measured = 0, currentTarget = 0,
   speedIntegral = 0, currentIntegral = 0}

(* Runs 2,000 ticks; the answer is a checksum of the speed at each. *)
fun benchmark () =
  let
    fun run (tick, state, sum) =
      if tick = 2000 then sum
      else
        let
          val state = step (tick, state)
          val speed = #speed (#motor state)
        in run (tick + 1, state, (sum * 31 + speed) mod 65521) end
  in run (0, atRest, 0) end

val check = 48040

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
