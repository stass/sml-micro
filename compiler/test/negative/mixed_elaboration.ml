(* expect-error: Cannot create values of the private type Infer.closed *)
(* Binders are numbered per elaboration, and monomorphization looks an
   entry up in the environment of the program it settles.  A closed
   program pairing one elaboration's tree with another's environment
   would find each entry as a binder of the wrong elaboration, and some
   other function of the tree would be settled as the entry. *)

let mixed (a : Infer.closed) (b : Infer.closed) =
  Write_back.program { typed = a.typed; environment = b.environment }
