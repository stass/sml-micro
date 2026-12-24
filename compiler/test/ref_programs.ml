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

let fills_its_region =
  ( "a ref whose place in a region leaves an array no room",
    "fun f (n : int) =\n\
    \  region r limit 40 in\n\
    \    let val p = ref n at r in p := !p + 1; Array.sub (Array.newIn (r, 8, 1), 0) + !p end\n\
    \  end\n\
     fun main () = f 1" )
