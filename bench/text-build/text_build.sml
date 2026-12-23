(* text-build: a long text built from pieces, a page of device status.

   main () runs the benchmark [iterations] times and returns 5103, the check
   value, or the first result that differs from it.  One iteration builds a
   page of [rows] table rows, each from its own pieces, with a line of
   totals that grows by one piece at a time, and takes a checksum of its
   characters. *)

val iterations = 1

val rows = 120

val names =
  Vector.fromList
    ["pump", "valve <in>", "valve <out>", "fan & filter", "heater",
     "door \"A\"", "level"]
val states =
  Vector.fromList ["off", "starting", "on", "failed: < 3 V & retrying"]

(* A text whose characters stand for themselves on the page. *)
fun escape text =
  String.translate
    (fn #"<" => "&lt;" | #">" => "&gt;" | #"&" => "&amp;" | #"\"" => "&quot;"
      | c => String.str c)
    text

fun element (name, content) =
  String.concat ["<", name, ">", content, "</", name, ">"]

fun pick (texts, i) = Vector.sub (texts, i mod Vector.length texts)

fun row i =
  let
    val cells =
      [Int.toString i, escape (pick (names, i)), escape (pick (states, i * i)),
       Int.toString (i * 37 mod 1000) ^ "." ^ Int.toString (i mod 10)]
  in
    element ("tr",
      String.concat (List.map (fn cell => element ("td", cell)) cells))
  end

(* The rows of each state, as "off 12, starting 40, ". *)
fun totals () =
  let
    fun count state =
      let
        fun from (i, n) =
          if i = rows then n
          else if i * i mod Vector.length states = state then
            from (i + 1, n + 1)
          else from (i + 1, n)
      in from (0, 0) end
    fun line (state, text) =
      if state = Vector.length states then text
      else
        line (state + 1,
          text ^ escape (Vector.sub (states, state)) ^ " "
            ^ Int.toString (count state) ^ ", ")
  in line (0, "") end

(* One mark for each row, added to the text one by one. *)
fun marks () =
  let
    fun from (i, text) =
      if i = rows then text
      else from (i + 1, text ^ (if i * i mod 4 = 0 then "." else "*"))
  in from (0, "") end

fun page () =
  element ("html",
    String.concatWith "\n"
      [element ("p", totals ()), element ("pre", marks ()),
       element ("table",
         String.concatWith "\n" (List.tabulate (rows, row)))])

fun benchmark () =
  let
    val text = page ()
    val size = String.size text
    fun checksum (i, sum) =
      if i = size then sum
      else
        checksum (i + 1,
          (sum * 31 + Char.ord (String.sub (text, i))) mod 65521)
  in checksum (0, size mod 65521) end

val check = 5103

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
