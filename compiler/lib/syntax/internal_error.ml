(* Internal_error: the compiler's one internal-error funnel.  It lives in
   the lowest library, syntax, so every library above it, exact numbers
   and typing included, stops through [at] or [unlocated]; only the
   command line catches [Stop].  Entry points: [at], [unlocated]. *)

exception Stop of { span : Span.t option; what : string }

let at span what = raise (Stop { span = Some span; what })

let unlocated what = raise (Stop { span = None; what })
