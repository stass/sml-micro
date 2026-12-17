(* Basis: the Basis files that Basis_text holds, parsed once, in order.

   Entry point: [declarations].  Callers: whoever elaborates a program
   (Infer.program's [basis]). *)

let parse (path, text) =
  match Parse.program text with
  | Ok declarations -> declarations
  | Error error ->
      Internal_error.unlocated
        (Printf.sprintf
           "the Basis file %s does not parse: %s"
           path
           (Parse.describe error))

let parsed = lazy (List.concat_map parse Basis_text.files)

let declarations () = Lazy.force parsed
