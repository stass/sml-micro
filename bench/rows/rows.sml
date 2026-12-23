(* rows: a table of rows with keys, after the operations of
   js-framework-benchmark.

   Its page, operations and texts follow js-framework-benchmark, licensed
   under the Apache License, Version 2.0; see LICENSE-APACHE.  Written anew
   for SMLMicro with fewer rows, other words and a library of its own.

   main () runs the benchmark [iterations] times and returns 84113199, the
   check value, or the first result that differs from it.  One iteration
   opens the page and plays the operations to it [rounds] times, each a
   click in the document: create, replace, update every tenth row, select,
   swap, remove, append and clear. *)

val iterations = 1
val rounds = 4
val checkValue = 84113199

(* The rows that a click creates or appends. *)
val created = 24
val appended = 12

type row = {id : int, label : string}

(* The state of the page; random is the state of the generator of labels. *)
type state = {rows : row list, selected : int option, nextId : int,
              random : u32}

datatype event =
    Create
  | Append
  | UpdateSome
  | Clear
  | Swap
  | Select of int
  | Remove of int

datatype part =
    Page of state
  | Command of {label : string, event : event}
  | RowOf of {row : row, selected : bool}

val adjectives = vector
  ["quiet", "narrow", "bright", "heavy", "simple", "round", "early", "plain"]
val colors = vector
  ["red", "green", "blue", "gray", "white", "black", "yellow", "brown"]
val nouns = vector
  ["lamp", "door", "clock", "bridge", "stone", "ladder", "wheel", "basket"]

(* A linear congruential generator's next state, and a word that its high
   bits pick. *)
fun pick (words, random) =
  let val random = random * 0w1103515245 + 0w12345 in
    (Vector.sub (words, U32.toInt (U32.shiftRight (random, 0w16)) mod
                        Vector.length words),
     random)
  end

fun newRows ({nextId, random, ...} : state, count) =
  let
    fun make (id, random, rows) =
      if id = nextId + count then (List.rev rows, random)
      else
        let
          val (adjective, random) = pick (adjectives, random)
          val (color, random) = pick (colors, random)
          val (noun, random) = pick (nouns, random)
          val label = String.concatWith " " [adjective, color, noun]
        in make (id + 1, random, {id = id, label = label} :: rows) end
  in make (nextId, random, []) end

(* The second row and the last but one change places. *)
fun swap rows =
  let
    val table = Vector.fromList rows
    val other = Vector.length table - 2
  in
    List.tabulate (Vector.length table, fn i =>
      Vector.sub (table, if i = 1 then other else if i = other then 1 else i))
  end

fun update (event, state as {rows, selected, nextId, random} : state) : state =
  let
    fun withRows rows =
      {rows = rows, selected = selected, nextId = nextId, random = random}
  in
    case event of
      Create =>
        let val (rows, random) = newRows (state, created) in
          {rows = rows, selected = NONE, nextId = nextId + created,
           random = random}
        end
    | Append =>
        let val (more, random) = newRows (state, appended) in
          {rows = rows @ more, selected = selected, nextId = nextId + appended,
           random = random}
        end
    | UpdateSome =>
        let
          fun renew (_, []) = []
            | renew (i, (row as {id, label}) :: rest) =
                (if i mod 10 = 0 then {id = id, label = label ^ " !!!"}
                 else row)
                :: renew (i + 1, rest)
        in withRows (renew (0, rows)) end
    | Clear => {rows = [], selected = NONE, nextId = nextId, random = random}
    | Swap => withRows (swap rows)
    | Select id =>
        {rows = rows, selected = SOME id, nextId = nextId, random = random}
    | Remove id => withRows (List.filter (fn row => #id row <> id) rows)
  end

fun isSelected (SOME selected, id : int) = selected = id
  | isSelected (NONE, _) = false

fun render part =
  case part of
    Page {rows, selected, ...} =>
      host (Division, [Class "container"],
        [host (Header, [],
           [host (Heading, [], [Text "SMLMicro rows"]),
            Part (Place, Command {label = "Create rows", event = Create}),
            Part (Place, Command {label = "Append rows", event = Append}),
            Part (Place, Command {label = "Update every 10th row",
                                  event = UpdateSome}),
            Part (Place, Command {label = "Clear", event = Clear}),
            Part (Place, Command {label = "Swap rows", event = Swap})]),
         host (Table, [Class "table"],
           List.map (fn row => Part (Key (#id row),
                                     RowOf {row = row,
                                            selected = isSelected (selected,
                                                                   #id row)}))
                    rows)])
  | Command {label, event} =>
      control (Button, [Class "command"], OnClick event, [Text label])
  | RowOf {row = {id, label}, selected} =>
      host (Row, if selected then [Class "danger"] else [],
        [host (Cell, [Class "number"], [Text (Int.toString id)]),
         host (Cell, [Class "label"],
           [control (Anchor, [], OnClick (Select id), [Text label])]),
         host (Cell, [Class "action"],
           [control (Anchor, [], OnClick (Remove id),
                    [host (Span, [Class "cross"], [])])]),
         host (Cell, [Class "rest"], [])])

fun compare (shown, part) =
  case (shown, part) of
    (Page _, Page _) => Changed
  | (Command {label = shown, ...}, Command {label, ...}) =>
      if shown = label then Same else Changed
  | (RowOf {row = shown, selected = was}, RowOf {row, selected}) =>
      if #id shown = #id row andalso was = selected
         andalso #label shown = #label row
      then Same else Changed
  | _ => Another

(* The elements that the session clicks, as paths in the document. *)
fun command place = On ([0, place + 1], Click)
fun labelOf place = On ([1, place, 1, 0], Click)
fun crossOf place = On ([1, place, 2, 0], Click)

val session : event step list =
  [command 0, command 0, command 2, labelOf 1, labelOf 5, command 4,
   crossOf 3, crossOf 10, command 1, command 2, command 3]

val noRows = {rows = [], selected = NONE, nextId = 1, random = 0w1}

val program = {page = Page, update = update, render = render,
               compare = compare}

fun main () =
  repeat (fn () => play (program, noRows,
                         session, rounds),
          checkValue, iterations)
