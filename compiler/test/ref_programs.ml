(* Ref_programs: programs whose answer tells a ref made a value from one that
   something else reads or writes.

   The first programs keep their refs to themselves: loops, joins that wrote
   different values, refs of several leaves, a ref made again in each pass.
   In the others a ref is stored, returned, passed on, captured by a closure
   or one of two that a test chose, or is written in a region or read for what
   a region gives. *)

open Build_programs

let value name text = { name; text; outcome = Value }
let fault name text = { name; text; outcome = Fault }

(* Nodes that reach themselves through a ref: each is an object, held by one
   reference wherever it lies, so a change through one holder is seen through
   the others, and a region has room for an array of them by that word. *)
let linked =
  [
    value "a list of nodes turned round in place"
      "datatype node = End | Node of u32 * node ref\n\
       fun build (n : u32, rest : node) = if n = 0w0 then rest else build (n - 0w1, Node (n, ref rest))\n\
       fun turn (done : node, End) = done\n\
      \  | turn (done, this as Node (_, next)) = let val rest = !next in next := done; turn (this, rest) end\n\
       fun digits (End, sum : u32) = sum | digits (Node (n, next), sum) = digits (!next, sum * 0w10 + n)\n\
       fun main () = U32.toInt (digits (turn (End, build (0w6, End)), 0w0))";
    value "a node held in two places and changed through one"
      "datatype node = End | Node of u32 * node ref\n\
       fun size (End, n : int) = n | size (Node (_, next), n) = size (!next, n + 1)\n\
       fun main () =\n\
      \  let val last = Node (0w2, ref End) val a = ref last val b = Node (0w1, ref last) in\n\
      \    (case last of Node (_, next) => next := Node (0w3, ref End) | End => ());\n\
      \    size (!a, 0) * 10 + size (b, 0)\n\
      \  end";
    value "disks on a tower of options"
      "datatype disk = Disk of u32 * disk option ref\n\
       fun push (tower : disk option array, k : int, disk as Disk (_, next)) =\n\
      \  (next := Array.sub (tower, k); Array.update (tower, k, SOME disk))\n\
       fun pop (tower : disk option array, k : int) =\n\
      \  case Array.sub (tower, k) of\n\
      \    SOME (disk as Disk (_, next)) => (Array.update (tower, k, !next); next := NONE; disk)\n\
      \  | NONE => Disk (0w9, ref NONE)\n\
       fun move (tower, n : int, from : int, onto : int) =\n\
      \  if n = 0 then 0\n\
      \  else\n\
      \    let\n\
      \      val over = 3 - from - onto\n\
      \      val a = move (tower, n - 1, from, over)\n\
      \      val () = push (tower, onto, pop (tower, from))\n\
      \    in a + 1 + move (tower, n - 1, over, onto) end\n\
       fun sizes (NONE, sum : u32) = sum | sizes (SOME (Disk (n, next)), sum) = sizes (!next, sum * 0w10 + n)\n\
       fun main () =\n\
      \  let val tower = Array.array (3, NONE : disk option) in\n\
      \    List.app (fn n => push (tower, 0, Disk (n, ref NONE))) [0w3, 0w2, 0w1];\n\
      \    move (tower, 3, 0, 2) * 10000 + U32.toInt (sizes (Array.sub (tower, 2), 0w0)) * 10\n\
      \    + (case Array.sub (tower, 0) of NONE => 1 | SOME _ => 0)\n\
      \  end";
    value "two datatypes that reach each other through refs"
      "datatype page = Page of u32 * entry ref\n\
       and entry = Last | Entry of page ref\n\
       fun sum (Page (n, next), k : int) =\n\
      \  if k = 0 then n else case !next of Last => n | Entry page => n + sum (!page, k - 1)\n\
       fun main () =\n\
      \  let\n\
      \    val back = ref Last\n\
      \    val first = Page (0w5, back)\n\
      \    val () = back := Entry (ref (Page (0w70, ref (Entry (ref first)))))\n\
      \  in U32.toInt (sum (first, 4)) end";
    value "a pair around a node in a ref"
      "datatype item = Item of u32 * (item * u32) option ref\n\
       fun walk (Item (n, next), sum : u32) =\n\
      \  case !next of NONE => sum + n | SOME (item, k) => walk (item, (sum + n) * 0w10 + k)\n\
       fun main () =\n\
      \  let val a = ref NONE val item = Item (0w4, a) in\n\
      \    a := SOME (Item (0w2, ref (SOME (Item (0w1, ref NONE), 0w3))), 0w5); U32.toInt (walk (item, 0w0))\n\
      \  end";
    value "a cell of any type"
      "datatype 'a cell = Cell of 'a * 'a cell option ref\n\
       fun length (Cell (_, next), n : int) = case !next of NONE => n | SOME cell => length (cell, n + 1)\n\
       fun main () =\n\
      \  let\n\
      \    val a = Cell (0w1, ref NONE) val Cell (_, next) = a\n\
      \    val u = Cell ((), ref NONE) val Cell ((), after) = u\n\
      \    val t = Cell ((\"text\", 3), ref (SOME (Cell ((\"\", 4), ref NONE))))\n\
      \  in\n\
      \    next := SOME (Cell (0w2, ref (SOME (Cell (0w3, ref NONE)))));\n\
      \    after := SOME u;\n\
      \    after := SOME (Cell ((), ref NONE));\n\
      \    length (a, 1) * 100 + length (u, 1) * 10 + (case t of Cell ((s, n), next) => String.size s + n + length (t, 0))\n\
      \  end";
    value "nodes in a region around refs of it"
      "datatype node = End | Node of u32 * node ref\n\
       fun link (r, n : u32, next : local node ref) = Node (n, next) at r\n\
       fun first (Node (n, next)) = (case !next of End => n | Node (m, _) => n * 0w10 + m) | first End = 0w0\n\
       fun main () =\n\
      \  region r limit 128 in\n\
      \    let\n\
      \      val a = ref End at r\n\
      \      val b = ref (Node (0w7, ref End)) at r\n\
      \      val x = Node (0w1, a) at r\n\
      \    in\n\
      \      a := Node (0w2, ref End);\n\
      \      U32.toInt (first x * 0w10000 + first (link (r, 0w3, b)) * 0w100 + first (link (r, 0w4, a)))\n\
      \    end\n\
      \  end";
    value "a constant node beside one that is built"
      "datatype place = Near of u32 | Far of u32 * place ref\n\
       val origin = Near 0w3\n\
       fun sum (Near a) = a | sum (Far (a, next)) = a * 0w10 + sum (!next)\n\
       fun main () =\n\
      \  let val next = ref origin val far = Far (0w4, next) val old = sum far in\n\
      \    next := Far (0w5, ref (Near 0w6)); U32.toInt (old * 0w1000 + sum far * 0w10 + sum origin)\n\
      \  end";
    value "a region with room for an array of nodes at a word each"
      "datatype node = End | Node of u32 * node ref\n\
       fun main () =\n\
      \  region r limit 24 in\n\
      \    let val nodes = Array.newIn (r, 4, End) in\n\
      \      Array.update (nodes, 3, Node (0w7, ref End));\n\
      \      case Array.sub (nodes, 3) of End => 0 | Node (n, _) => U32.toInt n\n\
      \    end\n\
      \  end";
    value "nodes in a region around borrowed bytes, a region's bytes and its closures"
      "datatype hook = Last | View of bytes | Hook of (int -> int) * hook ref\n\
       fun call (Hook (f, next), x : int) = call (!next, f x)\n\
      \  | call (View b, x) = x * 10 + Bytes.length b\n\
      \  | call (Last, x) = x\n\
       fun borrowed (b : local bytes) = region r limit 32 in call (View b at r, 1) end\n\
       fun closures (k : int) =\n\
      \  region r limit 128 in\n\
      \    let\n\
      \      val inner = ref (Hook (fn x => x * 2, ref Last)) at r\n\
      \      val outer = Hook ((fn x => x + k) at r, inner) at r\n\
      \      val old = call (outer, 1)\n\
      \    in\n\
      \      inner := View (Bytes.buildHeap <<1:u8, 2:u8, 3:u8, 4:u8>>);\n\
      \      old * 1000 + call (outer, 1) * 10 + call (View (Bytes.buildIn (r, <<1:u8, 2:u8>>)) at r, 0)\n\
      \    end\n\
      \  end\n\
       fun main () = borrowed (Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>) * 100000 + closures 3";
    value "a pair of a tree and a ref that leads elsewhere, built where no object is"
      "datatype 'a entry = Entry of 'a * int option ref\n\
       datatype tree = Leaf | Tree of tree entry\n\
       @noheap fun entry (t : tree, r : int option ref) = Entry (t, r)\n\
       fun sum (Leaf) = 0\n\
      \  | sum (Tree (Entry (t, r))) = (case !r of NONE => 1 | SOME n => n) + sum t * 10\n\
       fun main () =\n\
      \  let val a = ref NONE val t = Tree (entry (Tree (entry (Leaf, a)), ref (SOME 3))) in\n\
      \    a := SOME 7; sum t\n\
      \  end";
    value "a node that only one of its holders keeps"
      "datatype node = End | Node of u32 * node ref\n\
       fun fill (End, n : u32) = End\n\
      \  | fill (this as Node (_, next), n) = if n = 0w0 then this else (next := Node (n, ref End); fill (!next, n - 0w1))\n\
       fun last (this as Node (n, next)) = (case !next of End => n | after => last after) | last End = 0w0\n\
       fun main () =\n\
      \  let val first = Node (0w9, ref End) val kept = fill (first, 0w5) val again = fill (kept, 0w2) in\n\
      \    U32.toInt (last first * 0w100 + last kept * 0w10 + last again)\n\
      \  end";
  ]

let programs =
  [
    value "a counter of a loop"
      "fun f (n : int) = let val i = ref 0 in while !i < n do i := !i + 1; !i end\n\
       fun main () = f 10 * 100 + f 0";
    value "two counters that swap"
      "fun f (n : int) =\n\
      \  let val a = ref 1 val b = ref 2 val i = ref 0 in\n\
      \    while !i < n do let val t = !a in a := !b; b := t + !b; i := !i + 1 end;\n\
      \    !a * 1000 + !b\n\
      \  end\n\
       fun main () = f 7 + f 8 + f 0";
    value "a write on some paths of a case"
      "fun f (n : int) =\n\
      \  let val r = ref 5 val s = ref 0 in\n\
      \    (case n of 0 => () | 1 => r := 7 | 2 => s := !r | 3 => (r := 9; s := !r) | _ => ());\n\
      \    !r * 10 + !s\n\
      \  end\n\
       fun main () = (((f 0 * 100 + f 1) * 100 + f 2) * 100 + f 3) * 10 + f 4 mod 7";
    value "a write on some paths of a match with fields"
      "datatype t = A of int | B of int * int | C | D\n\
       fun f (x : t) =\n\
      \  let val r = ref 5 in\n\
      \    (case x of A n => r := n | B (n, m) => if n = m then r := n + m else () | C => () | D => r := 1);\n\
      \    !r\n\
      \  end\n\
       fun main () = (((f (A 3) * 10 + f (B (2, 2))) * 10 + f (B (1, 2))) * 10 + f C) * 10 + f D";
    value "a write in a guard that fails into a rule other tests reach"
      "fun f (n : int, limit : int) =\n\
      \  let val r = ref 3 in\n\
      \    case n of\n\
      \      0 if (r := 5; limit > 5) => 1\n\
      \    | 1 if (r := !r * 2; limit > 6) => 2\n\
      \    | 2 => 4\n\
      \    | _ => !r * 10 + n\n\
      \  end\n\
       fun main () =\n\
      \  ((((f (0, 1) * 100 + f (1, 1)) * 100 + f (2, 1)) * 100 + f (3, 1)) mod 65521) * 10\n\
      \  + f (0, 6) + f (1, 9)";
    value "a write in a guard that fails into a rule with fields"
      "datatype t = A of int * int | B of int | C\n\
       fun f (x : t, limit : int) =\n\
      \  let val r = ref 3 in\n\
      \    case x of\n\
      \      A (n, _) if (limit > 2 andalso (r := n + 1; n > 5)) => n\n\
      \    | A (n, m) => n * 10 + m + !r\n\
      \    | B n if (r := n; limit > 5) => n\n\
      \    | _ => !r\n\
      \  end\n\
       fun main () =\n\
      \  ((f (A (1, 2), 1) * 100 + f (A (2, 4), 3)) * 100 + f (A (6, 1), 3)) * 1000\n\
      \  + f (B 7, 1) * 100 + f (C, 3) + f (B 8, 9)";
    value "nested loops, the inner counter made in each pass"
      "fun f (n : int) =\n\
      \  let val i = ref 0 val sum = ref 0 in\n\
      \    while !i < n do\n\
      \      let val j = ref (!i) in\n\
      \        while !j < n do (if !j mod 3 = 1 then sum := !sum + !j * !i else (); j := !j + 1);\n\
      \        i := !i + 1\n\
      \      end;\n\
      \    !sum\n\
      \  end\n\
       fun main () = f 9";
    value "a loop that a flag ends"
      "fun f (n : int) =\n\
      \  let val going = ref true val i = ref 0 in\n\
      \    while !going do (i := !i + 1; if !i * !i > n then going := false else ()); !i\n\
      \  end\n\
       fun main () = f 50 * 100 + f 0";
    value "a ref of several leaves, of which one is written"
      "fun f (n : int) =\n\
      \  let val r = ref (1, 2.5, (true, n)) val i = ref 0 in\n\
      \    while !i < 4 do (r := (#1 (!r) + 1, #2 (!r) * 2.0, (!i = 2, !i)); i := !i + 1);\n\
      \    let val (a, b, (c, d)) = !r in a * 1000 + Real.trunc b * 10 + (if c then 5 else 3) + d end\n\
      \  end\n\
       fun main () = f 6";
    value "a ref of a list"
      "fun f (n : int) =\n\
      \  let val r = ref [] val i = ref 0 in\n\
      \    while !i < n do (r := !i :: !r; i := !i + 1);\n\
      \    List.foldl (fn (x, sum) => sum * 3 + x) 0 (!r)\n\
      \  end\n\
       fun main () = f 8";
    value "one leaf read of a ref passed on"
      "fun first (r : (int * real * int * int) ref) = #1 (!r)\n\
       fun last (r : (int * real * int * int) ref, n : int) =\n\
      \  if n = 0 then #4 (!r) else (r := (n, 0.5, n, #4 (!r) + n); last (r, n - 1))\n\
       fun main () = let val r = ref (3, 1.5, 4, 5) in first r * 1000 + last (r, 4) * 10 + first r end";
    fault "a fault between two writes"
      "fun f (n : int) =\n\
      \  let val r = ref 1 in r := 10; r := !r div n; !r end\n\
       fun main () = f 5 + f 0";
    fault "a write whose value overflows and is never read"
      "fun f (n : int) = let val r = ref n in r := !r * 1000000; n end\n\
       fun main () = f 3 + f 3000000";
    value "the order of a write and what reads the ref beside it"
      "fun f (n : int) =\n\
      \  let val r = ref n in !r * 100 + (r := !r + 1; !r) * 10 + (r := 3; !r) end\n\
       fun main () = f 4";
    value "a ref stored in another"
      "fun f (n : int) =\n\
      \  let val r = ref n val s = ref r in !s := n + 1; r := !r * 2; !(!s) end\n\
       fun main () = f 4";
    value "a ref stored in a value"
      "datatype cell = Cell of int ref\n\
       fun bump (Cell r) = r := !r + 1\n\
       fun many (c, n) = if n = 0 then () else (bump c; many (c, n - 1))\n\
       fun f (n : int) = let val r = ref n val c = Cell r in many (c, 3); r := !r * 2; many (c, 2); !r end\n\
       fun main () = f 4";
    value "a ref returned"
      "fun counter (n : int) = let val r = ref n in r := !r + 1; r end\n\
       fun use (r : int ref, n : int) = if n = 0 then !r else (r := !r + n; use (r, n - 1))\n\
       fun main () = let val r = counter 4 val s = counter 4 in use (r, 3) * 100 + !r + use (s, 0) end";
    value "one of two refs that a test chose"
      "fun f (n : int) =\n\
      \  let val a = ref 1 val b = ref 2 val c = if n > 3 then a else b in\n\
      \    c := !c + 10; !a * 100 + !b\n\
      \  end\n\
       fun main () = f 1 * 10000 + f 5";
    value "a ref written by a closure"
      "fun f (n : int) =\n\
      \  let val r = ref 0 val add = fn x => r := !r + x in\n\
      \    List.app add [1, 2, n]; r := !r * 10; List.app add [n]; !r\n\
      \  end\n\
       fun main () = f 4";
    value "a ref that a closure keeps"
      "fun counter (n : int) = let val r = ref n in fn () => (r := !r + 1; !r) end\n\
       fun twice g = g () * 100 + g ()\n\
       fun main () = let val g = counter 3 val h = counter 7 in twice g * 10000 + twice h + g () end";
    value "a ref written in a region"
      "fun f (n : int) =\n\
      \  let val sum = ref 1 val i = ref 0 in\n\
      \    while !i < n do\n\
      \      (region r limit 64 in let val p = ref (!i) at r in sum := !sum * 2 + !p end end; i := !i + 1);\n\
      \    !sum\n\
      \  end\n\
       fun main () = f 6";
    value "a ref written before each of two ends of a region"
      "fun f (n : int) =\n\
      \  let val sum = ref 1 in\n\
      \    let val x = region r limit 64 in\n\
      \      let val p = ref n at r in\n\
      \        case n mod 3 of 0 => (sum := !p + 7; 1) | 1 => (sum := !p * 5; 2) | _ => 3\n\
      \      end\n\
      \    end in !sum * 10 + x end\n\
      \  end\n\
       fun main () = (f 3 * 1000 + f 4) * 1000 + f 5";
    value "a ref read in a region and written about it"
      "fun f (n : int) =\n\
      \  let val sum = ref 1 in\n\
      \    sum := n;\n\
      \    let val x = region r limit 64 in let val p = ref (!sum) at r in !p + !sum end end in\n\
      \      sum := !sum * 10 + x; !sum\n\
      \    end\n\
      \  end\n\
       fun main () = f 6";
    value "what a region gives, read from a ref"
      "fun f (n : int) =\n\
      \  let val sum = ref n in\n\
      \    let val x = region r limit 64 in (ref n at r; !sum) end in sum := x + 1; !sum * 100 + x end\n\
      \  end\n\
       fun main () = f 6";
    value "a ref made and written in one region"
      "fun f (n : int) =\n\
      \  region r limit 64 in\n\
      \    let val sum = ref 0 val i = ref 0 in\n\
      \      while !i < n do (sum := !sum + !i; i := !i + 1); !sum\n\
      \    end\n\
      \  end\n\
       fun main () = f 6";
  ]

(* Objects with refs in their payload: those whose refs live only there, and
   those that a use of the ref as a value of its own keeps as objects. *)
let held =
  [
    value "a field written between two reads of it"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun twice (Cell {count, name, ...}) = let val old = !count in count := old + name; old * 100 + !count end\n\
       fun main () = let val c = Cell {count = ref 3, name = 4, id = 5, more = 1} in twice c * 1000 + twice c end";
    value "a field written through another name of its object"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun f (Cell {count = a, ...}, Cell {count = b, ...}) = let val old = !a in b := old + 1; !a * 10 + old end\n\
       fun main () = let val c = Cell {count = ref 3, name = 4, id = 5, more = 1} val d = Cell {count = ref 7, name = 1, id = 2, more = 1} in f (c, c) * 100 + f (c, d) end";
    value "one ref in two objects"
      "datatype node = End | Node of u32 * node ref * u32 ref\n\
       fun bump (Node (_, _, n)) = n := !n + 0w1 | bump End = ()\n\
       fun read (Node (k, _, n)) = k * 0w100 + !n | read End = 0w0\n\
       fun main () = let val n = ref 0w5 val a = Node (0w1, ref End, n) val b = Node (0w2, ref a, n) in bump a; bump b; U32.toInt (read a * 0w1000 + read b) end";
    value "one ref in the objects that a loop makes"
      "datatype node = End | Node of {value : u32 ref, a : u32, b : u32, next : node}\n\
       fun bump End = () | bump (Node {value, a, next, ...}) = (value := !value + a; bump next)\n\
       fun read (Node {value, ...}) = !value | read End = 0w0\n\
       fun build (count, 0w0, acc) = acc | build (count, n, acc) = build (count, n - 0w1, Node {value = count, a = n, b = 0w0, next = acc})\n\
       fun main () = let val l = build (ref 0w0, 0w3, End) in bump l; U32.toInt (read l) end";
    value "one ref in the objects of a loop, by way of a second name"
      "datatype node = End | Node of {count : u32 ref, id : u32, next : node}\n\
       fun build (total, 0w0, acc) = acc | build (total, n, acc) = build (total, n - 0w1, Node {count = total, id = n, next = acc})\n\
       fun bump End = () | bump (Node {count, id, next}) = (count := !count + id; bump next)\n\
       fun read End = 0w0 | read (Node {count, ...}) = !count\n\
       fun main () = let val l = build (ref 0w0, 0w4, End) in bump l; U32.toInt (read l) end";
    value "one ref in two fields of an object"
      "datatype pair = End | Pair of {x : int ref, y : int ref, a : int, next : pair}\n\
       fun set (End, k) = () | set (Pair {x, next, a, ...}, k) = if k = 0 then x := 5 else set (next, k - 1)\n\
       fun get (End, k) = 0 | get (Pair {y, next, a, ...}, k) = if k = 0 then !y + a else get (next, k - 1)\n\
       fun make (n, acc) = if n = 0 then acc else let val r = ref n in make (n - 1, Pair {x = r, y = r, a = n * 100, next = acc}) end\n\
       fun main () = let val p = make (3, End) in set (p, 1); get (p, 1) end";
    value "one ref in fields of two datatypes"
      "datatype one = E1 | One of {x : int ref, a : int, b : int, next : one}\n\
       datatype two = E2 | Two of {y : int ref, a : int, b : int, next : two}\n\
       fun set (E1, k) = () | set (One {x, next, ...}, k) = if k = 0 then x := 5 else set (next, k - 1)\n\
       fun get (E2, k) = 0 | get (Two {y, next, ...}, k) = if k = 0 then !y else get (next, k - 1)\n\
       fun make (n, p, q) = if n = 0 then (set (p, 1); get (q, 1)) else let val r = ref n in make (n - 1, One {x = r, a = n, b = 0, next = p}, Two {y = r, a = n, b = 0, next = q}) end\n\
       fun main () = make (3, E1, E2)";
    value "a ref of an object passed on"
      "datatype node = End | Node of u32 * node ref * u32 ref\n\
       fun down (r : u32 ref, n) = if n = 0 then !r else (r := !r + 0w3; down (r, n - 1) + down (r, 0))\n\
       fun main () = case Node (0w1, ref End, ref 0w5) of End => 0 | Node (k, _, r) => (r := 0w2; U32.toInt (down (r, 4) * 0w10 + !r + k))";
    value "a ref of an object captured"
      "datatype node = End | Node of u32 * node ref * u32 ref\n\
       fun apply (f : unit -> u32, n) = if n = 0 then f () else (f (); apply (f, n - 1))\n\
       fun main () = case Node (0w1, ref End, ref 0w5) of End => 0 | Node (_, _, r) => U32.toInt (apply (fn () => (r := !r + 0w1; !r), 3) * 0w10 + !r)";
    value "a ref of an object kept in an array"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun main () = let val Cell {count, name, ...} = Cell {count = ref 3, name = 4, id = 5, more = 1} val kept = Array.array (2, count)\n\
       in Array.sub (kept, 1) := name + 5; !count end";
    value "one of two refs of an object"
      "datatype pair = Pair of {left : int ref, right : int ref, id : int, more : int}\n\
       fun put (Pair {left, right, ...}, first) = let val r = if first then left else right in r := !r * 2; !left * 10 + !right end\n\
       fun main () = let val p = Pair {left = ref 1, right = ref 3, id = 0, more = 1} in put (p, true) * 100 + put (p, false) end";
    value "a ref written before and after its object is made"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun total (this as Cell {count, name, id, ...}, n) = if n = 0 then !count + name + id else (count := !count + n; total (this, n - 1))\n\
       fun f n = let val count = ref n val () = count := !count + 1 val c = Cell {count = count, name = 10, id = 20, more = 1} in count := !count * 2; total (c, 3) * 100 + !count end\n\
       fun main () = f 4";
    value "a ref written after its object is made"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun read (Cell {count, name, id, ...}) = !count * 100 + name + id\n\
       fun f n = let val count = ref n val c = Cell {count = count, name = 10, id = 20, more = 1} in if n > 3 then count := !count * 2 else (); read c + !count end\n\
       fun main () = f 4 * 10000 + f 2";
    value "a ref in an object that is made in a region block"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun read (Cell {count, name, id, ...}) = (count := !count + 1; !count * 100 + name + id)\n\
       fun f n = let val count = ref n val x = region r limit 64 in let val c = Cell {count = count, name = 10, id = 20, more = 1} in read c + !(ref n at r) end end in !count * 1000 + x end\n\
       fun main () = f 4";
    value "an object and its ref in a region"
      "datatype cell = Cell of {count : int ref, name : int, id : int, more : int}\n\
       fun f n = region r limit 128 in let val c = Cell {count = ref n at r, name = 10, id = 20, more = 1} at r in case c of Cell {count, name, id, ...} => (count := !count + name; !count * 100 + id) end end\n\
       fun main () = f 4";
    value "fields of several words"
      "datatype wide = Wide of {big : u64 ref, pair : (u32 * u32) option ref, small : u8 ref, text : string ref}\n\
       fun step (Wide {big, pair, small, text}) = (big := !big + 0wx100000001; pair := (case !pair of NONE => SOME (0w1, 0w2) | SOME (a, b) => SOME (b, a + b)); small := !small + 0w200; text := !text ^ \"x\")\n\
       fun sum (Wide {big, pair, small, text}) = U64.toInt (U64.shiftRight (!big, 0w32)) * 1000 + U64.toInt (U64.andb (!big, 0wxff)) * 100 + (case !pair of NONE => 0 | SOME (a, b) => U32.toInt (a * 0w10 + b)) + U8.toInt (!small) + String.size (!text)\n\
       fun main () = let val w = Wide {big = ref 0w7, pair = ref NONE, small = ref 0w100, text = ref \"ab\"} in step w; step w; step w; sum w end";
    value "a ref in one of two constructors with an object"
      "datatype tree = Node of {left : tree, count : u32 ref} | Leaf of u32 * u32 * u32 * u32\n\
       fun f (Leaf (a, b, c, d)) = a + b * c + d | f (Node {left, count}) = (count := !count + 0w1; !count * 0w100 + f left)\n\
       fun build (t, n) = if n = 0w0 then t else build (Node {left = t, count = ref n}, n - 0w1)\n\
       fun main () = let val t = build (Leaf (0w1, 0w2, 0w3, 0w4), 0w3) in U32.toInt (f t + f t) end";
    value "a queue changed at both ends while it is built"
      "datatype node = End | Node of u32 * node ref * u32 ref\n\
       fun last (this as Node (_, next, _)) = (case !next of End => this | more => last more) | last End = End\n\
       fun push (End, n) = Node (n, ref End, ref (n * 0w2)) | push (front, n) = (case last front of End => () | Node (_, next, count) => (next := Node (n, ref End, ref 0w1); count := !count + n); front)\n\
       fun build (front, n) = if n = 0w0 then front else build (push (front, n), n - 0w1)\n\
       fun sum (End, s : u32) = s | sum (Node (n, next, count), s) = sum (!next, s * 0w3 + n + !count)\n\
       fun main () = U32.toInt (sum (build (End, 0w9), 0w0) mod 0w100000)";
  ]

let fills_its_region =
  ( "a ref whose place in a region leaves an array no room",
    "fun f (n : int) =\n\
    \  region r limit 40 in\n\
    \    let val p = ref n at r in p := !p + 1; Array.sub (Array.newIn (r, 8, 1), 0) + !p end\n\
    \  end\n\
     fun main () = f 1" )
