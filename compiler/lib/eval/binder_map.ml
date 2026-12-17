(* Binder_map: Map.Make over Value_var, whose compare orders binders by
   identity.  Callers: Value.env, Eval. *)

include Map.Make (Value_var)
