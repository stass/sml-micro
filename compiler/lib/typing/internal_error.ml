(* Internal_error: the typing library's one internal-error funnel.  Every
   module of the library stops through [at] or [unlocated]; only the
   command line catches [Stop].  Entry points: [at], [unlocated]. *)

exception Stop of { span : Span.t option; what : string }

let at span what = raise (Stop { span = Some span; what })

let unlocated what = raise (Stop { span = None; what })
