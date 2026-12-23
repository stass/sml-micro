(* number-text: integers and real numbers written as text and read back.

   main () runs the benchmark [iterations] times and returns 4123, the check
   value, or the first result that differs from it.  One iteration writes
   and reads [count] integers, and as many real numbers in two forms, and
   takes a checksum of the integers and of the texts of fixed form.  The
   other form is each language's own, so only the value it reads back as is
   checked. *)

val iterations = 1

val count = 200

(* The numbers of 31 bits of a pseudorandom sequence. *)
fun random (state : u32 ref) =
  (state := !state * 0w1103515245 + 0w12345;
   U32.shiftRight (!state, 0w1))

fun mix (sum, x) = (sum * 31 + x mod 65521) mod 65521

fun mixText (sum, text) =
  let
    val size = String.size text
    fun from (i, sum) =
      if i = size then sum
      else from (i + 1, mix (sum, Char.ord (String.sub (text, i))))
  in from (0, sum) end

(* 10^n for each n below 16, exact. *)
val powers =
  Vector.fromList
    [1.0, 10.0, 100.0, 1000.0, 10000.0, 100000.0, 1000000.0, 10000000.0,
     100000000.0, 1000000000.0, 10000000000.0, 100000000000.0,
     1000000000000.0, 10000000000000.0, 100000000000000.0,
     1000000000000000.0]

(* Reads a decimal number: a sign or none, digits, a point with more digits
   or none, and an exponent of ten or none.  With 15 digits or fewer and a
   power of ten of the table, both are exact, so one operation gives the
   nearest double.  Any other number is NONE; what follows an exponent's
   digits is not looked at, as Int.fromString reads. *)
fun readReal text =
  let
    val size = String.size text
    fun charAt i = if i < size then String.sub (text, i) else #"\000"
    fun digits (i, value, read) =
      if Char.isDigit (charAt i) then
        let val digit = Char.ord (charAt i) - Char.ord #"0" in
          digits (i + 1, value * 10.0 + Real.fromInt digit, read + 1)
        end
      else (i, value, read)
    val negative = charAt 0 = #"~"
    val (point, whole, leading) = digits (if negative then 1 else 0, 0.0, 0)
    val (stop, value, read) =
      if charAt point = #"." then digits (point + 1, whole, leading)
      else (point, whole, leading)
    val exponent =
      if stop = size then SOME 0
      else if charAt stop = #"E" then
        Int.fromString (String.extract (text, stop + 1, NONE))
      else NONE
    fun scaled exponent =
      let val power = exponent - (read - leading) in
        if read = 0 orelse read > 15 orelse abs power > 15 then NONE
        else
          let
            val value =
              if power < 0 then value / Vector.sub (powers, ~ power)
              else value * Vector.sub (powers, power)
          in SOME (if negative then ~ value else value) end
      end
  in Option.mapPartial scaled exponent end

(* An integer of any size, more often a small one. *)
fun integer state =
  let
    val shift = random state mod 0w31
    val x = U32.toInt (U32.shiftRight (random state, shift))
  in if U32.andb (random state, 0w1) = 0w0 then x else ~ x end

fun benchmark () =
  let
    val state = ref 0w42
    fun integers (0, sum) = sum
      | integers (n, sum) =
          let
            val x = integer state
            val text = Int.toString x
          in
            case Int.fromString text of
              NONE => ~1
            | SOME y =>
                if y <> x then ~2
                else integers (n - 1, mix (mixText (sum, text), y))
          end
    (* A real number of three decimal places: each form keeps it whole. *)
    fun reals (0, sum) = sum
      | reals (n, sum) =
          let
            val x = Real.fromInt (Int.rem (integer state, 100000000)) / 1000.0
            val fixed = Real.fmt (StringCvt.FIX (SOME 3)) x
            val shortest = Real.toString x
          in
            case (readReal fixed, readReal shortest) of
              (SOME y, SOME z) =>
                if Real.== (x, y) andalso Real.== (x, z) then
                  reals (n - 1, mixText (sum, fixed))
                else ~3
            | _ => ~4
          end
    val sum = integers (count, 0)
  in if sum < 0 then sum else reals (count, sum) end

val check = 4123

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
