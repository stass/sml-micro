(* expect-error: but an expression was expected of type Match_check.checked *)
(* A closed program that did not come through the match check reaches the
   evaluator and lowering with a match that may cover no value of its
   subject, or a rule that can never be chosen: the build would run, and
   compile, a match the language refuses. *)

let unchecked (closed : Infer.closed) = Write_back.program closed
