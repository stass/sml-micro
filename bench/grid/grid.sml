(* grid: a table of cells, of which few change at each step.

   main () runs the benchmark [iterations] times and returns 586369476, the
   check value, or the first result that differs from it.  One iteration
   opens the page and plays [steps] steps to it: a tick, which changes three
   cells, or a click on a cell. *)

val iterations = 1
val steps = 120
val checkValue = 586369476

val width = 14
val height = 10

(* The levels of the cells, row by row, each from 0 to 9; random is the state
   of the generator of changes. *)
type state = {rows : int vector vector, random : u32}

datatype event =
    Tick
  | Raise of int * int

datatype part =
    Board of state
  | Line of {row : int, levels : int vector}
  | Field of {row : int, column : int, level : int}

(* A linear congruential generator's next state, and a number below bound from
   its high bits. *)
fun draw (random, bound) =
  let val random = random * 0w1103515245 + 0w12345 in
    (U32.toInt (U32.shiftRight (random, 0w16)) mod bound, random)
  end

fun raised (rows, row, column) =
  let
    val levels = Vector.sub (rows, row)
    val level = (Vector.sub (levels, column) + 1) mod 10
  in Vector.update (rows, row, Vector.update (levels, column, level)) end

fun update (event, {rows, random} : state) : state =
  case event of
    Raise (row, column) => {rows = raised (rows, row, column), random = random}
  | Tick =>
      let
        fun change (0, rows, random) = {rows = rows, random = random}
          | change (left, rows, random) =
              let
                val (row, random) = draw (random, height)
                val (column, random) = draw (random, width)
              in change (left - 1, raised (rows, row, column), random) end
      in change (3, rows, random) end

fun classOf level =
  if level < 4 then "low" else if level < 8 then "middle" else "high"

fun render part =
  case part of
    Board {rows, ...} =>
      host (Table, [Class "grid"],
        List.tabulate (height, fn row =>
          Part (Place, Line {row = row, levels = Vector.sub (rows, row)})))
  | Line {row, levels} =>
      host (Row, [],
        List.tabulate (width, fn column =>
          Part (Place, Field {row = row, column = column,
                              level = Vector.sub (levels, column)})))
  | Field {row, column, level} =>
      control (Cell, [Class (classOf level)], OnClick (Raise (row, column)),
               [Text (Int.toString level)])

fun sameLevels (a, b) = Vector.collate Int.compare (a, b) = EQUAL

fun compare (shown, part) =
  case (shown, part) of
    (Board _, Board _) => Changed
  | (Line a, Line b) =>
      if #row a = #row b andalso sameLevels (#levels a, #levels b) then Same
      else Changed
  | (Field a, Field b) =>
      if #level a = #level b andalso #column a = #column b
         andalso #row a = #row b
      then Same else Changed
  | _ => Another

val session : event step list =
  List.tabulate (steps, fn step =>
    if step mod 4 = 3 then On ([step mod height, step mod width], Click)
    else Send Tick)

val coldBoard = {rows = Vector.tabulate (height, fn row =>
                          Vector.tabulate (width, fn column =>
                            (row * column) mod 10)),
                 random = 0w1}

val program = {page = Board, update = update, render = render,
               compare = compare}

fun main () =
  repeat (fn () => play (program, coldBoard, session, 1),
          checkValue, iterations)
