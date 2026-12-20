(* Vector.fromList under every name, each read through its body: a top-level
   alias, a structure renaming Vector, a binding in a structure, a val
   inside a function and a value passed to a function.  At int each is
   accepted with a list of a region; at a list holding a `local` vector
   each is refused, at the application where it is named, and at the
   function built for the use where it is a value. *)
type bytes = u8 vector

val make = Vector.fromList

structure V = Vector

structure Build = struct val vector = Vector.fromList end

fun apply (f : local bytes list -> bytes vector, xs : local bytes list) = f xs

fun applyInts (f : local int list -> int vector, xs : local int list) = f xs

val hello : bytes = Vector.fromList [0w104 : u8]

fun aliasInts () = region r limit 64 in Vector.length (make ((1 :: []) at r)) end
fun pathInts () = region r limit 64 in Vector.length (V.fromList ((1 :: []) at r)) end
fun structureInts () = region r limit 64 in Vector.length (Build.vector ((1 :: []) at r)) end
fun localInts () =
  let val h : local int list -> int vector = Vector.fromList
  in region r limit 64 in Vector.length (h ((1 :: []) at r)) end end
fun valueInts () = region r limit 64 in Vector.length (applyInts (Vector.fromList, (1 :: []) at r)) end

fun aliasBytes (frame : local bytes) =
  region r limit 64 in Vector.length (make ((frame :: []) at r)) end
fun pathBytes (frame : local bytes) =
  region r limit 64 in Vector.length (V.fromList ((frame :: []) at r)) end
fun structureBytes (frame : local bytes) =
  region r limit 64 in Vector.length (Build.vector ((frame :: []) at r)) end
fun localBytes (frame : local bytes) =
  let val h : local bytes list -> bytes vector = Vector.fromList
  in region r limit 64 in Vector.length (h ((frame :: []) at r)) end end
fun valueBytes (frame : local bytes) =
  region r limit 64 in Vector.length (apply (Vector.fromList, (frame :: []) at r)) end

fun main () =
  aliasInts () + pathInts () + structureInts () + localInts () + valueInts ()
  + aliasBytes hello + pathBytes hello + structureBytes hello + localBytes hello
  + valueBytes hello
