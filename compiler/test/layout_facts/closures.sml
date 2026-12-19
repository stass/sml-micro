(* Closures: each fn's closure is a shape whose payload is the words of
   its captures in order.  [one] captures a u32, one scalar word; [two]
   a real (two scalar words), a u32 ref and a boxed datatype (each a
   reference); [nested] another closure, a function value (a reference);
   [none] nothing, a header alone. *)

datatype tree = Leaf | Node of tree * u32 * tree

fun app (f : u32 -> u32) = f 1

fun main () =
  let
    val k : u32 = 3
    val d = 2.5
    val r = ref (4 : u32)
    val t = Node (Leaf, 5, Leaf)
    val one = fn (x : u32) => x + k
    val two = fn (x : u32) =>
      (if d > 1.0 then x else 0) + !r
      + (case t of Leaf => 0 | Node (_, n, _) => n)
    val nested = fn (x : u32) => one x + app one
    val none = fn (x : u32) => x
  in
    app one + app two + app nested + app none
  end
