(* expect-error: but an expression was expected of type Write_back.t *)
(* A tree that did not come through Write_back reaches monomorphization
   without its primitives written back, or beside the values of another
   tree, and lowering could take a primitive for a function value or
   write a value over a binder of the same id. *)

let settled names (typed : Typed_tree.program) entries =
  Mono.program names typed entries
