(* expect-error: but an expression was expected of type Locality_check.accepted *)
(* Closures held to the captures of a core program a pass made after the
   locality verdict would let a pass change a function's captures and its
   closures alike unseen. *)

let held (decided : Core_check.t) = Ssa_check.captures decided
