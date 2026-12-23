(* astar: shortest paths over a grid with walls, by A*.

   main () runs the benchmark [iterations] times and returns 7482, the check
   value, or the first result that differs from it.  One iteration makes a
   grid, finds the paths between its corners and takes a checksum of their
   lengths and of the nodes the searches settled. *)

val iterations = 1

(* A grid of side by side nodes, one of four of them a wall. *)
val side = 32

(* Where a node stands in a search. *)
datatype standing = Unseen | Open | Settled

(* steps is the length of the shortest path found so far from the start,
   whose last step came from the node from. *)
datatype node =
  Node of {x : int, y : int, wall : bool, standing : standing ref,
           steps : int ref, from : node option ref}

fun random state =
  (state := (!state * 3877 + 29573) mod 139968; !state)

(* The nodes row by row.  No corner is a wall. *)
fun makeGrid state =
  let
    fun corner i = i = 0 orelse i = side - 1
    fun node i =
      let
        val x = i mod side
        val y = i div side
        val wall =
          random state < 139968 div 4 andalso not (corner x andalso corner y)
      in
        Node {x = x, y = y, wall = wall, standing = ref Unseen, steps = ref 0,
              from = ref NONE}
      end
  in Vector.tabulate (side * side, node) end

fun forget (Node {standing, steps, from, ...}) =
  (standing := Unseen; steps := 0; from := NONE)

(* The nodes to settle next: a heap of entries, the least cost first.  A
   node whose cost falls while it waits is added again; the entry with the
   old cost comes up after it is settled and is passed over. *)
type entry = {cost : int, node : node}
type queue = {entries : entry array, size : int ref}

fun add ({entries, size} : queue, entry : entry) =
  let
    fun rise i =
      let val parent = (i - 1) div 2 in
        if i > 0 andalso #cost (Array.sub (entries, parent)) > #cost entry then
          (Array.update (entries, i, Array.sub (entries, parent)); rise parent)
        else Array.update (entries, i, entry)
      end
  in rise (!size); size := !size + 1 end

fun takeLeast ({entries, size} : queue) =
  if !size = 0 then NONE
  else
    let
      val least = Array.sub (entries, 0)
      val () = size := !size - 1
      val moved = Array.sub (entries, !size)
      fun cost i = #cost (Array.sub (entries, i))
      fun sink i =
        let
          val left = 2 * i + 1
          val child =
            if left + 1 < !size andalso cost (left + 1) < cost left then
              left + 1
            else left
        in
          if child < !size andalso cost child < #cost moved then
            (Array.update (entries, i, Array.sub (entries, child)); sink child)
          else Array.update (entries, i, moved)
        end
    in sink 0; SOME least end

(* The nodes of the path that ends at a node, the start left out. *)
fun pathLength (Node {from, ...}) =
  case !from of NONE => 0 | SOME node => 1 + pathLength node

(* The length of the shortest path between two nodes, ~1 if there is none,
   and how many nodes the search settled. *)
fun search (grid, start as Node {standing, ...}, goal) =
  let
    val () = Vector.app forget grid
    val Node {x = goalX, y = goalY, ...} = goal
    (* No path from here to the goal is shorter. *)
    fun atLeast (Node {x, y, ...}) = abs (x - goalX) + abs (y - goalY)
    (* A node enters the queue at most once from each neighbor. *)
    val queue : queue =
      {entries = Array.array (4 * side * side + 1, {cost = 0, node = start}),
       size = ref 0}
    fun reach (node as Node {wall, standing, steps, from, ...}, length, last) =
      let
        val better =
          case !standing of
            Unseen => not wall
          | Open => length < !steps
          | Settled => false
      in
        if better then
          (standing := Open; steps := length; from := SOME last;
           add (queue, {cost = length + atLeast node, node = node}))
        else ()
      end
    fun settle count =
      case takeLeast queue of
        NONE => (~1, count)
      | SOME {node as Node {x, y, standing, steps, ...}, ...} =>
          (case !standing of
             Settled => settle count
           | _ =>
               (standing := Settled;
                if x = goalX andalso y = goalY then (pathLength node, count + 1)
                else
                  let
                    fun step (x, y) =
                      if x < 0 orelse x >= side orelse y < 0 orelse y >= side
                      then ()
                      else
                        reach (Vector.sub (grid, y * side + x), !steps + 1,
                          node)
                  in
                    step (x - 1, y); step (x + 1, y);
                    step (x, y - 1); step (x, y + 1);
                    settle (count + 1)
                  end))
  in
    standing := Open;
    add (queue, {cost = atLeast start, node = start});
    settle 0
  end

fun benchmark () =
  let
    val grid = makeGrid (ref 42)
    fun corner (x, y) =
      Vector.sub (grid, y * (side - 1) * side + x * (side - 1))
    fun path (start, goal, sum) =
      let val (length, settled) = search (grid, corner start, corner goal) in
        ((sum * 31 + length) * 31 + settled) mod 65521
      end
    val sum = path ((0, 0), (1, 1), 0)
    val sum = path ((1, 0), (0, 1), sum)
  in path ((0, 1), (1, 1), sum) end

val check = 7482

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
