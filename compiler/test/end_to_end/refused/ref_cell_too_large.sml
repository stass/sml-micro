(* refused: needs a cell of 258 payload words, more than the 256 a ref's cell may hold *)
(* A ref whose cell is over the limit of a shape with a reference bitmap
   (design 6, "Limits"): 129 reals are 258 payload words.  The program's
   shapes refuse it where it names the type, before any stage that does
   not compile objects yet. *)

fun make () = make ()

fun main () =
  let
    val r :
      (real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real * real * real * real *
       real * real * real * real * real * real * real * real) ref =
      make ()
  in () end
