(* The operations on refs, arrays and vectors take the object they read
   or write in place at a parameter their type marks `local`, so each
   applies to a value placed in a region and the block keeps none of
   them.  The agreement run holds the checker's findings, none, to the
   specification's on the native rows the print reads from those
   types. *)
fun main () =
  region r limit 512 in
    let val a = Array.newIn (r, 4, 0)
        val c = ref 7 at r
        val v = Vector.tabulateIn (r, 3, fn i => i * 2)
    in
      Array.update (a, 1, !c);
      Array.sub (a, 1) + Array.length a + Vector.sub (v, 2) + Vector.length v
    end
  end
