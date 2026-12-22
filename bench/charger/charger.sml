(* charger: a battery charger's state machine, over a simulated cell.

   main () runs the benchmark [iterations] times and returns 56230, the check
   value, or the first result that differs from it. One iteration runs 4,000
   ticks and takes a checksum of the state and the voltage at each. *)

val iterations = 1

(* A charger for one lithium cell.  A tick is a second; voltages are in
   millivolts, currents in milliamperes and temperatures in degrees
   Celsius. *)

datatype fault = TooHot | TooCold | Timeout | Overvoltage

datatype state =
    Unplugged
  | Precharge of int            (* the tick it began *)
  | ConstantCurrent of int      (* the tick it began *)
  | ConstantVoltage of int      (* the ticks the current has been low *)
  | Full
  | Fault of fault * int        (* the ticks until it is tried again *)

type reading = {plugged : bool, voltage : int, current : int, temperature : int}

(* The current a state asks for, at the cell's voltage without a current. *)
fun setpoint (state, voltage) =
  case state of
    Precharge _ => 50
  | ConstantCurrent _ => 500
  | ConstantVoltage _ => Int.max (0, (4220 - voltage) * 5)
  | Unplugged => 0
  | Full => 0
  | Fault _ => 0

fun temperatureFault t =
  if t > 45 then SOME TooHot else if t < 0 then SOME TooCold else NONE

fun begin (tick, voltage) =
  if voltage < 3000 then Precharge tick else ConstantCurrent tick

(* The state after a tick with its reading. *)
fun step (tick, state, {plugged, voltage, current, temperature} : reading) =
  if not plugged then Unplugged
  else
    case (state, temperatureFault temperature) of
      (Unplugged, _) => begin (tick, voltage)
    | (Full, _) => if voltage < 4050 then ConstantCurrent tick else Full
    | (Fault (_, 0), SOME fault) => Fault (fault, 60)
    | (Fault (_, 0), NONE) => begin (tick, voltage)
    | (Fault (fault, ticks), _) => Fault (fault, ticks - 1)
    | (_, SOME fault) => Fault (fault, 60)
    | (_, NONE) if voltage > 4300 => Fault (Overvoltage, 600)
    | (Precharge since, NONE) =>
        if voltage >= 3000 then ConstantCurrent tick
        else if tick - since > 1200 then Fault (Timeout, 300)
        else state
    | (ConstantCurrent since, NONE) =>
        if voltage >= 4200 then ConstantVoltage 0
        else if tick - since > 3600 then Fault (Timeout, 300)
        else state
    | (ConstantVoltage low, NONE) =>
        if current >= 60 then ConstantVoltage 0
        else if low = 30 then Full
        else ConstantVoltage (low + 1)

(* A switch input whose change counts once it has read the same three times
   running. *)
type debounced = {level : bool, count : int}

fun debounce ({level, count} : debounced, raw : bool) : debounced =
  if raw = level then {level = level, count = 0}
  else if count = 2 then {level = raw, count = 0}
  else {level = level, count = count + 1}

(* The cell's voltage, from its charge in milliampere seconds and the
   current that flows. *)
fun cellVoltage (charge, current) =
  let
    val rest =
      if charge < 40000 then 2700 + charge div 100
      else if charge < 1000000 then 3100 + (charge - 40000) div 960
      else 4100 + (charge - 1000000) div 2000
  in rest + current div 10 end

(* The world outside: a plug that bounces, is loose for some ticks and is
   out for a minute, a warm spell, and a load that drains the cell while the
   charger is unplugged. *)
fun plugAt tick =
  if tick < 10 then tick mod 2 = 1
  else if tick >= 2500 andalso tick < 2560 then tick mod 7 = 0
  else tick <> 700 andalso tick <> 1500 andalso tick <> 1501

fun temperatureAt tick =
  if tick >= 900 andalso tick < 1000 then 47 else 20 + tick mod 5

fun number Unplugged = 0
  | number (Precharge _) = 1
  | number (ConstantCurrent _) = 2
  | number (ConstantVoltage _) = 3
  | number Full = 4
  | number (Fault (TooHot, _)) = 5
  | number (Fault (TooCold, _)) = 6
  | number (Fault (Timeout, _)) = 7
  | number (Fault (Overvoltage, _)) = 8

(* Charges a nearly empty cell for 4,000 ticks; the answer is a checksum of
   the state and the voltage at each. *)
fun benchmark () =
  let
    fun run (tick, state, plug, charge, sum) =
      if tick = 4000 then sum
      else
        let
          val plug = debounce (plug, plugAt tick)
          val plugged = #level plug
          val current = setpoint (state, cellVoltage (charge, 0))
          val voltage = cellVoltage (charge, current)
          val state =
            step (tick, state,
              {plugged = plugged, voltage = voltage, current = current,
               temperature = temperatureAt tick})
          val drain = if plugged then 0 else 200
          val charge = Int.max (0, charge + current - drain)
        in
          run (tick + 1, state, plug, charge,
               (sum * 31 + number state * 4096 + voltage) mod 65521)
        end
  in run (0, Unplugged, {level = false, count = 0}, 10000, 0) end

val check = 56230

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
