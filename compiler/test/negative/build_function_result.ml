(* expect-error: This extra argument is not expected *)
(* A pass that could build a function around a body of its choosing could
   have it return a value of its choosing in place of what the function
   computes.  A pass makes a function only as a clone of one, whose body
   is a copy: the clone takes no body. *)

let built names (g : Core_ir.func) (code : Core_ir.block) : Core_ir.func =
  Core_ir.clone names g ~name:g.name ~body:code
