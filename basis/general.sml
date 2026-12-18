(* General: SML's `order`, the functions that `o`, `before` and `:=` name
   (design 4, "What each operator means"), SML's `ignore` and `!`, also
   bound at the top level, and the deliberate fault (design 4, "The
   deliberate fault").  `!` and `assign` are the primitives over refs,
   bound directly so that each use is the primitive applied where it is
   written. *)

datatype order = LESS | EQUAL | GREATER

structure General = struct
  (* `f o g`: the function that applies `g`, then `f`. *)
  fun compose (f, g) x = f (g x)

  (* `a before b`: `a`, after both operands are evaluated. *)
  fun first (a, ()) = a

  (* Drops its argument: says that a result is not used. *)
  fun ignore _ = ()

  (* `!r`: what the ref `r` holds. *)
  val ! = Primitive.deref

  (* `r := v`: stores `v` into the ref `r`, and returns `()`. *)
  val assign = Primitive.assign

  (* `unreachable ()` ends the process with the fault `Unreachable`, in a
     branch the program's logic excludes.  Bound to the primitive, not
     wrapped in a function, so each application is the primitive applied
     where it is written, and the fault's PC maps to that line. *)
  val unreachable = Primitive.unreachableFault
end

val ignore = General.ignore
val ! = General.!
