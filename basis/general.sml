(* General: SML's `order` and the functions that `o` and `before` name
   (design 4, "What each operator means").  `:=` names `General.assign`,
   a native primitive, which Basis source has no way to bind (tracker
   basis_primitive_binding), so `:=` is refused. *)

datatype order = LESS | EQUAL | GREATER

structure General = struct
  (* `f o g`: the function that applies `g`, then `f`. *)
  fun compose (f, g) x = f (g x)

  (* `a before b`: `a`, after both operands are evaluated. *)
  fun first (a, ()) = a
end
