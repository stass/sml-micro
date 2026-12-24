(* Forwarding_programs: programs whose answer tells what a ref holds after a
   join or a round of a loop from what it held on one of the paths there.

   There is one for each way that two names can be one place: two arguments,
   an argument and a captured value, a ref read back from a ref, an array, a
   list or a node, one that a function gives, and the refs that one line makes
   in several rounds; and for each way that a write can hide: on one arm, in a
   called function, in a function value, in a later round, in a region. *)

open Build_programs

let value name text = { name; text; outcome = Value }

let joins =
  [
    value "one arm writes through the other name"
      {|fun f (r : int ref, s : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val a = !r in
      if a mod 3 = 0 then s := a + n else (if a mod 3 = 1 then r := a + 2 else ());
      (a + !r * 3 + f (r, s, n - 1)) mod 65521
    end
fun main () =
  let val r = ref 3 val s = ref 5 in f (r, r, 20) + f (r, s, 20) + f (s, r, 20) + !s * 7 end|};
    value "a limit stored on one arm, twice, with a write of another ref between"
      {|fun f (x : int ref, v : int ref, limit : int, n : int) : int =
  if n = 0 then !x + 100 * !v
  else
    let
      val () = x := !x + !v
      val a = if !x > limit then (x := limit; v := ~(!v); 1) else 0
      val b = if !x < 0 then (x := 0; v := 0 - !v; 10) else 0
    in
      (a + b + !x + 3 * f (x, v, limit, n - 1)) mod 65521
    end
fun main () =
  let val x = ref 3 val v = ref 7 in
    f (x, v, 40, 60) + f (v, v, 40, 9) + f (ref 1, ref ~2, 5, 30)
  end|};
    value "a limit stored on one arm, by refs that nothing makes one"
      {|fun f (x : int ref, v : int ref, limit : int, n : int) : int =
  if n = 0 then !x + 100 * !v
  else
    let
      val () = x := !x + !v
      val a = if !x > limit then (x := limit; v := ~(!v); 1) else 0
      val b = if !x < 0 then (x := 0; v := 0 - !v; 10) else 0
    in
      (a + b + !x + 3 * f (x, v, limit, n - 1)) mod 65521
    end
fun main () = f (ref 3, ref 7, 40, 60) + f (ref 1, ref ~2, 5, 30)|};
    value "an arm calls a function that writes"
      {|fun bump (r : int ref, n : int) : unit = if n = 0 then () else (r := !r + n; bump (r, n - 1))
fun f (r : int ref, s : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val a = !r in
      if n mod 2 = 0 then bump (s, 3) else ();
      (a * 5 + !r + f (r, s, n - 1)) mod 65521
    end
fun main () = let val r = ref 1 val s = ref 2 in f (r, r, 11) + f (r, s, 11) + f (s, r, 8) end|};
    value "an arm calls a function value that writes what it captured"
      {|fun f (r : int ref, g : int -> unit, n : int) : int =
  if n = 0 then !r
  else
    let val a = !r in
      if n mod 2 = 0 then g n else ();
      (a * 5 + !r + f (r, g, n - 1)) mod 65521
    end
fun pick (n : int, r : int ref, s : int ref) : int -> unit =
  if n = 0 then (fn k => r := !r + k) else (fn k => s := !s * 2 + k)
fun main () =
  let val r = ref 1 val s = ref 2 in
    f (r, pick (0, r, s), 9) + f (r, pick (1, r, s), 9) + f (s, pick (1, r, s), 9)
  end|};
    value "a ref captured and passed"
      {|fun main () =
  let
    val r = ref 4
    val s = ref 9
    fun f (q : int ref, n : int) : int =
      if n = 0 then !r
      else
        let val a = !r in
          if n mod 3 = 0 then q := a + n else ();
          (a * 7 + !r + f (if n mod 2 = 0 then r else s, n - 1)) mod 65521
        end
  in f (r, 25) + f (s, 25) * 3 end|};
    value "a ref read back from a ref"
      {|fun f (p : int ref ref, r : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val a = !r in
      if n mod 2 = 0 then !p := a + n else ();
      (a * 3 + !r + f (p, r, n - 1)) mod 65521
    end
fun main () =
  let val r = ref 4 val s = ref 6 val p = ref r in
    f (p, r, 9) + (p := s; f (p, r, 9)) + f (p, s, 9)
  end|};
    value "a ref read back from a list and from an array"
      {|fun nth (l : int ref list, i : int) : int ref =
  case l of [] => ref 0 | h :: t => if i = 0 then h else nth (t, i - 1)
fun f (l : int ref list, a : int ref array, r : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val x = !r in
      if n mod 2 = 0 then nth (l, n mod 3) := x + n
      else if n mod 5 = 0 then Array.sub (a, n mod 2) := x * 2
      else ();
      (x + 3 * !r + f (l, a, r, n - 1)) mod 65521
    end
fun main () =
  let
    val r = ref 1 val s = ref 2 val t = ref 3
    val a = Array.array (2, s)
  in
    Array.update (a, 1, r);
    f ([r, s, t], a, r, 25) + f ([t, s, r], a, s, 25) + f ([t, t, t], a, t, 25)
  end|};
    value "a ref that a function gives"
      {|fun pick (n : int, r : int ref, s : int ref) : int ref =
  if n = 0 then r else if n = 1 then s else pick (n - 2, r, s)
fun f (r : int ref, s : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val q = pick (n, r, s) val a = !r in
      if a mod 2 = 0 then q := a + 3 else (q := !q + 1);
      (a + !r * 9 + f (r, s, n - 1)) mod 65521
    end
fun main () = f (ref 1, ref 2, 25) + f (ref 4, ref 8, 26)|};
    value "leaves of a pair written on different arms"
      {|fun f (r : (int * int) ref, s : (int * int) ref, n : int) : int =
  if n = 0 then #1 (!r) + 10 * #2 (!r)
  else
    let val (a, b) = !r in
      if n mod 3 = 0 then r := (b, a + 1) else if n mod 3 = 1 then s := (a + n, b) else ();
      let val (c, d) = !r in (a + 2 * b + 3 * c + 4 * d + f (r, s, n - 1)) mod 65521 end
    end
fun main () = let val r = ref (1, 2) val s = ref (3, 4) in f (r, r, 20) + f (r, s, 20) end|};
  ]

let loops =
  [
    value "a ref that no round writes"
      {|fun f (r : int ref, a : int array, i : int, n : int, t : int) : int =
  if i >= n then t
  else (Array.update (a, i, t mod 7); f (r, a, i + 1, n, (t * !r + i) mod 65521))
fun main () =
  let val a = Array.array (9, 0) in
    f (ref 3, a, 0, 9, 1) + f (ref 4, a, 9, 9, 1) + f (ref 5, a, 4, 9, 1) + Array.sub (a, 5)
  end|};
    value "a loop that starts with a constant"
      {|fun f (r : int ref, s : int ref, a : int array, m : int) : int =
  let
    fun loop (i : int, t : int) : int =
      if i >= 9 then t
      else (Array.update (a, i, t mod 7); loop (i + 1, (t * !r + i) mod 65521))
    fun last (i : int, t : int) : int =
      if i >= 9 then t
      else (if i = m then s := !s + 4 else (); last (i + 1, (t * !r + i) mod 65521))
    fun none (i : int, t : int) : int =
      if i >= 9 then t + !s else (s := t + i; none (i + 1, (t * !r + !s) mod 65521))
  in (loop (0, 1) + last (0, 1) + none (0, 1) + none (9, 1)) mod 65521 end
fun main () =
  let val a = Array.array (9, 0) val r = ref 3 in
    f (r, ref 5, a, 3) + f (r, r, a, 3) + f (r, ref 1, a, 20) + Array.sub (a, 5)
  end|};
    value "what a round stores is what the next one reads"
      {|fun f (r : int ref, m : int) : int =
  let
    fun loop (i : int, t : int) : int =
      if i >= 20 then t
      else
        let val a = !r in
          if a mod 2 = 0 then r := a + m else if a mod 3 = 0 then r := a - i else ();
          loop (i + 1, (t * 3 + a) mod 65521)
        end
  in loop (0, 1) + !r end
fun main () = f (ref 3, 5) + f (ref 4, 1)|};
    value "a later round writes through the other name"
      {|fun f (r : int ref, s : int ref, i : int, t : int) : int =
  if i >= 12 then t
  else
    let val a = !r in
      if i mod 5 = 4 then s := a + i else ();
      f (r, s, i + 1, (t * 3 + a) mod 65521)
    end
fun main () =
  let val r = ref 3 val s = ref 5 in f (r, r, 0, 0) + f (r, s, 0, 0) + f (s, r, 0, 1) end|};
    value "names that change places in each round"
      {|fun f (r : int ref, s : int ref, i : int, t : int) : int =
  if i >= 15 then t + !r
  else (r := !r + i; f (s, r, i + 1, (t * 3 + !s + !r) mod 65521))
fun main () = let val r = ref 3 in f (r, r, 0, 0) + f (r, ref 8, 0, 0) end|};
    value "refs that one line makes in several rounds"
      {|fun f (old : int ref, i : int, t : int) : int =
  if i >= 15 then t + !old
  else
    let val new = ref (i * 2) in
      if i mod 3 = 0 then new := !old + 1 else if i mod 3 = 1 then old := !new + 5 else ();
      f (if i mod 4 = 0 then old else new, i + 1, (t * 3 + !old + 7 * !new) mod 65521)
    end
fun main () = f (ref 1, 0, 0)|};
    value "a nested loop writes what the outer one reads"
      {|fun inner (s : int ref, j : int) : unit =
  if j = 0 then () else (s := !s + j; inner (s, j - 1))
fun f (r : int ref, s : int ref, n : int) : int =
  let
    val i = ref 0
    val t = ref 0
  in
    while !i < n do
      (t := (!t * 3 + !r) mod 65521;
       if !i mod 4 = 1 then inner (s, !i) else ();
       i := !i + 1);
    !t
  end
fun main () = let val r = ref 3 val s = ref 5 in f (r, r, 13) + f (r, s, 13) + f (s, s, 0) end|};
    value "a ref made in a region of each round"
      {|fun f (r : int ref, i : int, t : int) : int =
  if i >= 9 then t
  else
    let
      val a = !r
      val x = region q limit 64 in let val c = ref (a + i) at q in c := !c + !r; !c end end
    in
      if x mod 2 = 0 then r := x else ();
      f (r, i + 1, (t * 3 + x + !r) mod 65521)
    end
fun main () = f (ref 3, 0, 0) + f (ref 4, 0, 1)|};
  ]

let node = "datatype node = End | Node of {value : int ref, next : node ref, name : int}\n"

let fields =
  [
    value "a field written through the other name of a node"
      (node
      ^ {|fun new (n : int) : node = Node {value = ref n, next = ref End, name = n}
fun f (a : node, b : node, n : int) : int =
  if n = 0 then 0
  else
    case a of
      End => 1
    | Node {value = v, next = _, name = k} =>
        (case b of
           End => 2
         | Node {value = w, next = _, name = _} =>
             let val x = !v in
               if n mod 3 = 0 then w := x + n else if n mod 3 = 1 then v := x + k else ();
               (x + 5 * !v + 3 * !w + f (a, b, n - 1)) mod 65521
             end)
fun main () = let val a = new 3 val b = new 4 in f (a, a, 20) + f (a, b, 20) + f (b, End, 3) end|});
    value "a walk that writes the node before"
      (node
      ^ {|fun build (n : int, tail : node) : node =
  if n = 0 then tail else build (n - 1, Node {value = ref n, next = ref tail, name = n * 3})
fun walk (prior : node, here : node, t : int) : int =
  case here of
    End => t
  | Node {value, next, name} =>
      let
        val x = !value
        val () =
          case prior of
            End => ()
          | Node {value = v, next = n, name = _} =>
              (v := !v + x; if name mod 2 = 0 then n := !next else ())
      in walk (here, !next, (t * 3 + !value + x) mod 65521) end
fun close (l : node, here : node) : unit =
  case here of
    End => ()
  | Node {next, ...} => (case !next of End => next := l | other => close (l, other))
fun rounds (l : node, n : int, t : int) : int =
  case l of
    End => t
  | Node {value, next, ...} =>
      if n = 0 then t
      else
        (value := !value + n;
         (case !next of End => () | Node {value = v, ...} => v := !v + 1);
         rounds (!next, n - 1, (t * 3 + !value) mod 65521))
fun main () =
  let val l = build (9, End) val a = walk (End, l, 0) val b = walk (l, l, 0) in
    close (l, l);
    a + b + rounds (l, 25, 0) + rounds (build (1, End), 1, 0)
  end|});
    value "the current node kept in a ref"
      (node
      ^ {|fun ring (n : int) : node =
  let
    val last = ref End
    val first = Node {value = ref n, next = last, name = n}
    fun more (i : int, tail : node) : node =
      if i = 0 then tail else more (i - 1, Node {value = ref i, next = ref tail, name = i})
  in last := more (n, first); first end
fun run (current : node ref, n : int, t : int) : int =
  if n = 0 then t
  else
    case !current of
      End => t
    | Node {value, next, name} =>
        (if !value mod 3 = 0 then (value := !value + name; current := !next)
         else if !value mod 3 = 1 then value := !value + n
         else (current := !next; value := !value * 2);
         run (current, n - 1, (t * 3 + !value) mod 65521))
fun main () = run (ref (ring 5), 60, 0) + run (ref End, 3, 7)|});
  ]

(* A new array in a region that may have no room for it comes in an option. *)
let arrays_in_options =
  [
    value "a ref that an array in an option holds"
      {|fun f (r : int ref, n : int) : int =
  region q limit 256 in
    case Array.tryNewIn (q, 3, r) of
      NONE => 0
    | SOME a =>
        let val x = !r val () = Array.sub (a, 1) := x + n in x * 1000 + !r end
  end
fun main () = f (ref 3, 5)|};
    value "an array that an array in an option holds"
      {|fun g (r : int array, n : int) : int =
  if n = 0 then 0 else
  (region q limit 256 in
    case Array.tryNewIn (q, 3, r) of
      NONE => 0
    | SOME a =>
        let val x = Array.sub (r, 0) val () = Array.update (Array.sub (a, 1), 0, x + n) in x * 1000 + Array.sub (r, 0) end
  end) + g (r, n - 1)
fun main () = g (Array.array (2, 3), 5)|};
    value "a ref of an array that an array in an option holds"
      {|fun f (r : int array ref, n : int) : int =
  if n = 0 then 0 else
  region q limit 256 in
    case Array.tryNewIn (q, 2, r) of
      NONE => 0
    | SOME a =>
        let
          val x = Array.length (!r)
          val () = Array.sub (a, 1) := Array.array (1, 0)
          val y = !r
        in x * 100 + Array.length y + Array.sub (y, 0) end
  end
fun main () = f (ref (Array.array (9, 3)), 5)|};
  ]

let more =
  [
    value "a ref captured by the function value that takes it"
      {|fun make (r : int ref) : int ref -> int =
  fn q => let val a = !r in q := a * 2 + 1; a + 10 * !r end
fun pick (n : int, r : int ref, s : int ref) : int ref -> int =
  if n = 0 then make r else if n = 1 then make s else pick (n - 2, r, s)
fun f (r : int ref, s : int ref, n : int) : int =
  if n = 0 then 0
  else ((pick (n, r, s)) r + (pick (n + 1, r, s)) r + 3 * f (s, r, n - 1)) mod 65521
fun main () = f (ref 3, ref 4, 12)|};
    value "a ref that a called function stores in a ref and in an array"
      {|fun put (p : int ref ref, a : int ref array, r : int ref, s : int ref, n : int) : unit =
  if n mod 2 = 0 then p := r
  else if n mod 3 = 0 then Array.update (a, 1, s)
  else if n > 9 then put (p, a, r, s, n - 4)
  else ()
fun f (p : int ref ref, a : int ref array, r : int ref, s : int ref, n : int) : int =
  if n = 0 then 0
  else
    let
      val () = put (p, a, r, s, n)
      val x = !r
      val () = !p := x + n
      val y = !r
      val z = !s
      val () = Array.sub (a, 1) := z + y
    in (x + 3 * y + 5 * z + 7 * !s + f (p, a, r, s, n - 1)) mod 65521 end
fun main () =
  let val other = ref 0 in f (ref other, Array.array (2, other), ref 3, ref 4, 9) end|};
    value "a ref stored in a region and read after it"
      {|fun f (r : int ref, n : int) : int =
  if n = 0 then !r
  else
    let val y = region q limit 64 in let val c = ref (n * 3) at q in r := !c + n; !r * 2 end end
    in (y + !r + 3 * f (r, n - 1)) mod 65521 end
fun main () = f (ref 3, 9)|};
    value "a ref that each round finds anew"
      {|fun f (a : int ref array, m : int) : int =
  let
    fun loop (i : int, t : int) : int =
      if i >= 11 then t
      else
        let val r = Array.sub (a, i mod 3) val x = !r in
          r := x + i * m;
          loop (i + 1, (t * 3 + x) mod 65521)
        end
  in loop (0, 0) + !(Array.sub (a, 0)) end
fun main () =
  let val a = Array.array (3, ref 5) in
    Array.update (a, 1, ref 7); f (a, 2) + f (a, 3)
  end|};
    value "a loop that may leave after its first read, its refs changing places"
      {|fun k (r : int ref, s : int ref, u : int ref, v : int ref, n : int, t : int) : int =
  if n = 0 then t else
  let fun lp (r : int ref, s : int ref, u : int ref, v : int ref, i : int, t : int) : int =
    if i >= 20 then t else
      let val x = !r in if x < 5 then t + x else lp (s, u, v, r, i + 1, (t * 3 + x) mod 65521) end
  in (lp (r, s, u, v, 0, t) + k (r, s, u, v, n - 1, t)) mod 65521 end
fun main () = k (ref 1, ref 2, ref 3, ref 4, 90, 0)|};
    value "one constant stored on every path, matched with fields"
      {|datatype node = End | Node of {value : int ref, next : node ref}
fun f (p : node ref, n : int) : int =
  if n = 0 then 1 else
  let
    val () = if n mod 2 = 0 then p := End else p := End
    val r = case !p of End => 7 | Node {value, ...} => (value := n; !value)
  in
    r + f (p, n - 1)
  end
fun main () = f (ref (Node {value = ref 1, next = ref End}), 30)|};
    value "one constant stored on two of three paths, matched with fields"
      {|datatype node = End | Node of {value : int ref, next : node ref}
fun f (p : node ref, q : node, n : int) : int =
  if n = 0 then 1 else
  let
    val () =
      if n mod 4 < 2 then
        (if n mod 2 = 0 then p := End else p := End;
         case !p of End => () | Node {value, ...} => value := n)
      else p := q
    val r = case !p of End => 7 | Node {value, ...} => (value := !value + n; !value)
  in
    (r * 3 + f (p, q, n - 1)) mod 65521
  end
fun main () = f (ref End, Node {value = ref 1, next = ref End}, 30)|};
  ]

let programs = joins @ loops @ fields @ arrays_in_options @ more
