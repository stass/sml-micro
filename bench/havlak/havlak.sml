(* Havlak's loop finder, ported from the Are We Fast Yet suite's version (its
   Java port) and changed: it is written anew in this language, on a smaller
   graph.  The notice of the loop finder, the graph and the builder:

   Copyright 2011 Google Inc.

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.

   The notices of the benchmark's shape and of the suite's vector, set and
   dictionary, over the same terms:

   Copyright (c) 2001-2016 Stefan Marr

   This code is based on the SOM class library.

   Copyright (c) 2001-2016 see AUTHORS.md file

   Permission is hereby granted, free of charge, to any person obtaining a copy
   of this software and associated documentation files (the 'Software'), to deal
   in the Software without restriction, including without limitation the rights
   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
   copies of the Software, and to permit persons to whom the Software is
   furnished to do so, subject to the following conditions:

   The above copyright notice and this permission notice shall be included in
   all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED 'AS IS', WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
   THE SOFTWARE.

   main () builds a control flow graph and finds its loops, [iterations]
   times, and returns 1650525, 10000 times the number of loops plus the
   number of blocks, when every run gave it, or the first result that differs
   from it. *)

val iterations = 1

(* The shape of the graph: trees of loops in a row, the outer loops of each,
   and the loops with two diamonds in each outer one. *)
val parallelTrees = 2
val outerLoops = 5
val innerLoops = 5

(* How often the loops of the graph are found: into the loop structure that is
   checked, dummyLoops times those of the first few blocks and once those of
   the whole graph; and findLoopIterations times those of the whole graph
   into a structure of their own. *)
val dummyLoops = 1
val findLoopIterations = 5

(* The suite's growable vector.  Taking the first element off leaves its
   place empty; the storage is made by the first append, with [capacity]
   places, and doubles when full. *)
datatype 'a growable =
    Growable of {capacity : int, storage : 'a array ref, first : int ref,
                 last : int ref}

val defaultCapacity = 10

fun newGrowable capacity =
  Growable {capacity = capacity, storage = ref (Array.fromList []),
            first = ref 0, last = ref 0}

fun append (Growable {capacity, storage, last, ...}, x) =
  let
    val old = !storage
    val places = Array.length old
  in
    if !last < places then ()
    else
      let
        val new = Array.array (if places = 0 then capacity else 2 * places, x)
      in
        Array.copy {src = old, dst = new, di = 0};
        storage := new
      end;
    Array.update (!storage, !last, x);
    last := !last + 1
  end

fun size (Growable {first, last, ...}) = !last - !first

fun nth (Growable {storage, ...}, i) = Array.sub (!storage, i)

fun removeFirst (Growable {storage, first, last, ...}) =
  if !first = !last then NONE
  else
    let val x = Array.sub (!storage, !first)
    in first := !first + 1; SOME x end

fun forEach f (Growable {storage, first, last, ...}) =
  let
    fun loop i =
      if i < !last then (f (Array.sub (!storage, i)); loop (i + 1)) else ()
  in loop (!first) end

fun hasSome p (Growable {storage, first, last, ...}) =
  let
    fun loop i =
      i < !last andalso (p (Array.sub (!storage, i)) orelse loop (i + 1))
  in loop (!first) end

(* The suite's set: a vector whose elements differ by same. *)
fun add same (set, x) =
  if hasSome (fn y => same (x, y)) set then () else append (set, x)

(* A basic block; its name, an index, is its identity. *)
datatype block =
    Block of {name : int, inEdges : block growable, outEdges : block growable}

fun sameBlock (Block {name = a, ...}, Block {name = b, ...}) = a = b

(* The suite's identity dictionary, here from blocks to integers: buckets of
   linked entries, twice as many once there are more entries than buckets. *)
datatype entry =
    End
  | Entry of {hash : u32, key : block, value : int ref, next : entry ref}

type dictionary = {buckets : entry array ref, count : int ref}

fun newDictionary () : dictionary =
  {buckets = ref (Array.array (16, End)), count = ref 0}

fun hashOf (Block {name, ...}) =
  let val h = U32.fromInt name
  in U32.xorb (h, U32.shiftRight (h, 0w16)) end

fun bucketIndex (buckets, hash) =
  U32.toInt (U32.andb (U32.fromInt (Array.length buckets - 1), hash))

(* The value of key, or NONE. *)
fun lookUp ({buckets, ...} : dictionary, key) =
  let
    val hash = hashOf key
    fun loop End = NONE
      | loop (Entry {hash = h, key = k, value, next}) =
          if h = hash andalso sameBlock (k, key) then SOME (!value)
          else loop (!next)
  in loop (Array.sub (!buckets, bucketIndex (!buckets, hash))) end

(* Doubles the buckets.  The entries of each go to the bucket of the same
   index or to the one as far above it as there were buckets, in order. *)
fun resize ({buckets, ...} : dictionary) =
  let
    val old = !buckets
    val oldLength = Array.length old
    val new = Array.array (2 * oldLength, End)
    fun split (End, low, high) = (low := End; high := End)
      | split (e as Entry {hash, next, ...}, low, high) =
          let val rest = !next in
            if U32.andb (hash, U32.fromInt oldLength) = 0w0 then
              (low := e; split (rest, next, high))
            else (high := e; split (rest, low, next))
          end
  in
    Array.appi (fn (i, entries) =>
      let
        val low = ref End
        val high = ref End
      in
        split (entries, low, high);
        Array.update (new, i, !low);
        Array.update (new, i + oldLength, !high)
      end) old;
    buckets := new
  end

fun insert (d as {buckets, count} : dictionary, key, value) =
  let
    val hash = hashOf key
    val i = bucketIndex (!buckets, hash)
    fun newEntry () =
      (count := !count + 1;
       Entry {hash = hash, key = key, value = ref value, next = ref End})
    fun loop (Entry {hash = h, key = k, value = old, next}) =
          if h = hash andalso sameBlock (k, key) then old := value
          else
            (case !next of
               End => next := newEntry ()
             | rest => loop rest)
      | loop End = Array.update (!buckets, i, newEntry ())
  in
    loop (Array.sub (!buckets, i));
    if !count > Array.length (!buckets) then resize d else ()
  end

(* The control flow graph: its blocks by name, the first of which is where
   it starts, and its edges. *)
datatype graph =
    Graph of {blocks : block growable, edges : (block * block) growable}

(* The block of that name, made if it is new; names are given in order. *)
fun createNode (Graph {blocks, ...}, name) =
  if name < size blocks then nth (blocks, name)
  else
    let
      val block = Block {name = name, inEdges = newGrowable 2,
                         outEdges = newGrowable 2}
    in append (blocks, block); block end

fun connect (graph as Graph {edges, ...}, from, to) =
  let
    val source as Block {outEdges, ...} = createNode (graph, from)
    val target as Block {inEdges, ...} = createNode (graph, to)
  in
    append (outEdges, target);
    append (inEdges, source);
    append (edges, (source, target))
  end

(* A loop: its basic blocks, the loops directly inside it and the one around
   it.  [counter] gives it an identity.  As in the original, a loop is the
   root when its nesting level was set to 0. *)
datatype loop =
    Loop of {counter : int, header : block option, reducible : bool,
             blocks : block growable, children : loop growable,
             parent : loop option ref, isRoot : bool ref,
             nestingLevel : int ref, depthLevel : int ref}

fun sameLoop (Loop {counter = a, ...}, Loop {counter = b, ...}) = a = b

fun newLoop (counter, header, reducible) =
  let val blocks = newGrowable defaultCapacity in
    Option.app (fn block => append (blocks, block)) header;
    Loop {counter = counter, header = header, reducible = reducible,
          blocks = blocks, children = newGrowable defaultCapacity,
          parent = ref NONE, isRoot = ref false, nestingLevel = ref 0,
          depthLevel = ref 0}
  end

fun setParent (child as Loop {parent, ...}, around as Loop {children, ...}) =
  (parent := SOME around;
   add sameLoop (children, child))

fun setNestingLevel (Loop {nestingLevel, isRoot, ...}, level) =
  (nestingLevel := level;
   if level = 0 then isRoot := true else ())

(* The loops found, the first being an artificial root around all. *)
type structureGraph = {root : loop, loops : loop growable}

fun newStructureGraph () : structureGraph =
  let
    val root = newLoop (0, NONE, true)
    val loops = newGrowable defaultCapacity
  in
    setNestingLevel (root, 0);
    append (loops, root);
    {root = root, loops = loops}
  end

fun createNewLoop ({loops, ...} : structureGraph, header, reducible) =
  let val loop = newLoop (size loops, SOME header, reducible)
  in append (loops, loop); loop end

(* Links the outermost loops to the root, then sets the levels of all from
   the root down. *)
fun calculateNestingLevel ({root, loops} : structureGraph) =
  let
    fun visit (loop as Loop {children, nestingLevel, depthLevel, ...}, depth) =
      (depthLevel := depth;
       forEach (fn child as Loop {nestingLevel = inner, ...} =>
         (visit (child, depth + 1);
          setNestingLevel (loop, Int.max (!nestingLevel, 1 + !inner))))
         children)
  in
    forEach (fn loop as Loop {isRoot, parent, ...} =>
      if !isRoot orelse Option.isSome (!parent) then ()
      else setParent (loop, root)) loops;
    visit (root, 0)
  end

(* A node of the union-find structure, one for each number of the
   depth-first search.  Its parent is NONE while it represents its set; its
   block is NONE when the search did not reach a block for the number. *)
datatype node =
    Node of {dfsNumber : int, parent : node option ref,
             block : block option ref, loop : loop option ref}

fun newNode dfsNumber =
  Node {dfsNumber = dfsNumber, parent = ref NONE, block = ref NONE,
        loop = ref NONE}

fun union (Node {parent, ...}, other) = parent := SOME other

(* The node that represents the set of node.  The nodes on the way get the
   parent of node, as in the original. *)
fun findSet (node as Node {parent, ...}) =
  let
    val passed = newGrowable defaultCapacity
    fun climb (n as Node {parent, ...}) =
      case !parent of
        NONE => n
      | SOME (up as Node {parent = above, ...}) =>
          (if Option.isSome (!above) then append (passed, n) else ();
           climb up)
    val representative = climb node
  in
    forEach (fn Node {parent = p, ...} => p := !parent) passed;
    representative
  end

datatype blockClass =
    Top          (* not set *)
  | NonHeader    (* a regular block *)
  | Reducible    (* the header of a reducible loop *)
  | Self         (* a loop of one block *)
  | Irreducible  (* the header of an irreducible loop *)
  | Dead         (* not reached *)

val unvisited = valOf Int.maxInt

(* Safeguard against pathological behavior of the algorithm. *)
val maxNonBackPreds = 32 * 1024

(* Applies f to the integers from i to n - 1 in turn. *)
fun upTo (i, n, f) = if i < n then (f i; upTo (i + 1, n, f)) else ()

(* What the algorithm keeps for each number of the depth-first search, and
   the number of each block.  [header] is the header of the loop that the
   node is in, [last] the last number given below it in the search. *)
datatype finder =
    Finder of {nonBackPreds : int growable array,
               backPreds : int growable array, number : dictionary,
               header : int array, class : blockClass array, last : int array,
               nodes : node array}

fun newFinder count =
  Finder {nonBackPreds =
            Array.tabulate (count, fn _ => newGrowable defaultCapacity),
          backPreds =
            Array.tabulate (count, fn _ => newGrowable defaultCapacity),
          number = newDictionary (), header = Array.array (count, 0),
          class = Array.array (count, Top), last = Array.array (count, 0),
          nodes = Array.tabulate (count, newNode)}

fun numberOf (Finder {number, ...}, block) =
  Option.getOpt (lookUp (number, block), unvisited)

(* Whether w is an ancestor of v in the tree of the depth-first search,
   whose preorder the numbers are. *)
fun isAncestor (Finder {last, ...}, w, v) =
  w <= v andalso v <= Array.sub (last, w)

(* Numbers block and what it reaches first from current on; the answer is
   the last number given. *)
fun search (finder as Finder {nodes, number, last, ...},
            block as Block {outEdges, ...}, current) =
  let
    val Node {block = nodeBlock, ...} = Array.sub (nodes, current)
    val lastId = ref current
  in
    nodeBlock := SOME block;
    insert (number, block, current);
    forEach (fn target =>
      if numberOf (finder, target) = unvisited then
        lastId := search (finder, target, !lastId + 1)
      else ()) outEdges;
    Array.update (last, current, !lastId);
    !lastId
  end

(* Step a: numbers the nodes; what is not reached stays unvisited. *)
fun initAllNodes (finder as Finder {number, ...}, blocks) =
  (forEach (fn block => insert (number, block, unvisited)) blocks;
   ignore (search (finder, nth (blocks, 0), 0)))

fun addNumber (set, v : int) = add (fn (a, b) => a = b) (set, v)

(* Step b: tells the edges into node w that come from a descendant, the back
   edges, from the others. *)
fun identifyEdges (finder as Finder {nodes, class, backPreds, nonBackPreds,
                                     ...}, w) =
  let val Node {block, ...} = Array.sub (nodes, w) in
    case !block of
      NONE => Array.update (class, w, Dead)
    | SOME (Block {inEdges, ...}) =>
        (Array.update (class, w, NonHeader);
         forEach (fn source =>
           let val v = numberOf (finder, source) in
             if v = unvisited then ()
             else if isAncestor (finder, w, v) then
               append (Array.sub (backPreds, w), v)
             else addNumber (Array.sub (nonBackPreds, w), v)
           end) inEdges)
  end

(* Step d: the pool starts with the sources of the back edges to w. *)
fun stepD (Finder {nodes, class, backPreds, ...}, w, pool) =
  forEach (fn v =>
    if v <> w then append (pool, findSet (Array.sub (nodes, v)))
    else Array.update (class, w, Self)) (Array.sub (backPreds, w))

(* Step e: goes up from node x of the pool.  A node found there that is no
   descendant of w is another way into the loop, which makes it irreducible;
   the others belong to the loop. *)
fun stepE (finder as Finder {nodes, class, nonBackPreds, ...}, w, pool,
           workList, x) =
  forEach (fn v =>
    let
      val y as Node {dfsNumber = found, ...} = findSet (Array.sub (nodes, v))
    in
      if not (isAncestor (finder, w, found)) then
        (Array.update (class, w, Irreducible);
         addNumber (Array.sub (nonBackPreds, w), found))
      else if found <> w
              andalso not (hasSome (fn Node {dfsNumber, ...} =>
                             dfsNumber = found) pool)
      then (append (workList, y); append (pool, y))
      else ()
    end) (Array.sub (nonBackPreds, x))

(* Collapses the pool into w, whose loop is new: the pool's blocks belong to
   it, and the loops they head are inside it. *)
fun setLoopAttributes (Finder {nodes, header, ...}, w, pool,
                       new as Loop {blocks, ...}) =
  let val target as Node {loop, ...} = Array.sub (nodes, w) in
    loop := SOME new;
    forEach (fn node as Node {dfsNumber, block, loop, ...} =>
      (Array.update (header, dfsNumber, w);
       union (node, target);
       case !loop of
         SOME inner => setParent (inner, new)
       | NONE => Option.app (fn b => add sameBlock (blocks, b)) (!block)))
      pool
  end

(* Builds the loop that w, the node of block, heads, if it does; false when
   the safeguard ends the search. *)
fun processHeader (finder as Finder {class, nonBackPreds, ...}, forest, w,
                   block) =
  let
    val pool = newGrowable defaultCapacity
    val workList = newGrowable defaultCapacity
    fun work () =
      case removeFirst workList of
        NONE => true
      | SOME (Node {dfsNumber = x, ...}) =>
          size (Array.sub (nonBackPreds, x)) <= maxNonBackPreds
          andalso (stepE (finder, w, pool, workList, x); work ())
    fun build reducible =
      setLoopAttributes (finder, w, pool,
                         createNewLoop (forest, block, reducible))
  in
    stepD (finder, w, pool);
    forEach (fn node => append (workList, node)) pool;
    if size pool <> 0 then Array.update (class, w, Reducible) else ();
    work ()
    andalso
      ((case Array.sub (class, w) of
          NonHeader => ()
        | Irreducible => build false
        | _ => build true);
       true)
  end

(* Finds the loops of graph and builds their forest with Havlak's algorithm,
   which is derived from Tarjan's; the names of the steps are those of his
   paper. *)
fun findLoops (Graph {blocks, ...}, forest : structureGraph) =
  let
    val count = size blocks
    val finder as Finder {nodes, ...} = newFinder count

    (* Step c: in the reverse of the numbering, so that inner headers come
       before those of the loops around them. *)
    fun stepC w =
      if w < 0 then ()
      else
        let val Node {block, ...} = Array.sub (nodes, w) in
          case !block of
            NONE => stepC (w - 1)
          | SOME b =>
              if processHeader (finder, forest, w, b) then stepC (w - 1)
              else ()
        end
  in
    initAllNodes (finder, blocks);
    upTo (0, count, fn w => identifyEdges (finder, w));
    stepC (count - 1)
  end

(* The builders below extend the graph from a block and give the last one
   they made. *)

(* The four blocks of an if with two branches. *)
fun buildDiamond (graph, start) =
  (connect (graph, start, start + 1);
   connect (graph, start, start + 2);
   connect (graph, start + 1, start + 3);
   connect (graph, start + 2, start + 3);
   start + 3)

(* A chain of n more blocks. *)
fun buildStraight (graph, start, n) =
  (upTo (0, n, fn i => connect (graph, start + i, start + i + 1));
   start + n)

(* A loop with two diamonds in it, each in a loop of its own. *)
fun buildBaseLoop (graph, from) =
  let
    val header = buildStraight (graph, from, 1)
    val diamond1 = buildDiamond (graph, header)
    val d11 = buildStraight (graph, diamond1, 1)
    val diamond2 = buildDiamond (graph, d11)
    val footer = buildStraight (graph, diamond2, 1)
  in
    connect (graph, diamond2, d11);
    connect (graph, diamond1, header);
    connect (graph, footer, from);
    buildStraight (graph, footer, 1)
  end

fun constructSimpleGraph graph =
  (ignore (buildBaseLoop (graph, 0));
   connect (graph, 0, 2))

fun constructGraph graph =
  let
    val n = ref 2
    fun outerLoop _ =
      let val top = !n in
        n := buildStraight (graph, !n, 1);
        upTo (0, innerLoops, fn _ => n := buildBaseLoop (graph, !n));
        let val bottom = buildStraight (graph, !n, 1) in
          connect (graph, !n, top);
          n := bottom
        end
      end
  in
    upTo (0, parallelTrees, fn _ =>
      (connect (graph, 2, !n + 1);
       n := !n + 1;
       upTo (0, outerLoops, outerLoop);
       connect (graph, !n, 1)))
  end

(* The suite's two results in one: 10000 times the number of loops found,
   the root included, plus the number of blocks. *)
fun benchmark () =
  let
    val blocks = newGrowable defaultCapacity
    val graph = Graph {blocks = blocks, edges = newGrowable defaultCapacity}
    val found = newStructureGraph ()
  in
    ignore (createNode (graph, 0));
    constructSimpleGraph graph;
    upTo (0, dummyLoops, fn _ => findLoops (graph, found));
    constructGraph graph;
    findLoops (graph, found);
    upTo (0, findLoopIterations, fn _ =>
      findLoops (graph, newStructureGraph ()));
    calculateNestingLevel found;
    size (#loops found) * 10000 + size blocks
  end

val check = 1650525

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
