datatype l = Nil | Cons of int * l
fun mk (r : region, n) = Cons (n, Cons (n, Nil) at r) at r
fun sum l = case l of Cons (a, t) => a + sum t | Nil => 0
fun count (r : region, n, acc) =
  if n = 0 then acc else (ref n at r; count (r, n - 1, acc + n))
fun nested (x : int) =
  region a limit 64 in
    let val p = ref x at a in
      region b limit 64 in
        let val g = (fn y => y + !p) at b in g 1 + sum (mk (b, x)) end
      end
    end
  end
fun loop (x : int) =
  region r limit 70000 in
    let val c = ref 0 in
      while !c < x do (ref 1 at r; c := !c + 1);
      !c + count (r, 3, 0)
    end
  end
fun guarded (x : int) =
  case x of
    0 if (region r limit 64 in !(ref 1 at r) = 1 end) => 1
  | _ => 2
fun arrays (n : int) =
  region r limit 256 in
    let val a = Array.newIn (r, n, 5) in
      case Array.tryNewIn (r, n, 1) of
        SOME b => Array.sub (a, n - 1) + Array.length b
      | NONE => 0
    end
  end
fun vectors (n : int) =
  region r limit 256 in
    let val v = Vector.tabulateIn (r, n, fn i => i * 3) in
      Vector.sub (v, n - 1) + Vector.length (Vector.fromListIn (r, [n, n]))
    end
  end
fun main () = nested 2 + loop 3 + guarded 0 + arrays 4 + vectors 3
