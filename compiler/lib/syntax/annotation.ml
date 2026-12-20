(* Annotation: the closed set of effect annotations and their names.

   Callers: Lexer (reserves the names, reads the annotations), Parser,
   Pretty, Parse (diagnostics), Infer and Lower (carry them to each core
   function), Effect_summary (the effects each forbids). *)

type t = Noheap | Noalloc | Nosuspend

let name = function
  | Noheap -> "noheap"
  | Noalloc -> "noalloc"
  | Nosuspend -> "nosuspend"

let spelling annotation = "@" ^ name annotation

let all = [ Noheap; Noalloc; Nosuspend ]

let of_name word = List.find_opt (fun annotation -> name annotation = word) all
