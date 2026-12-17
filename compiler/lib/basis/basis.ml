(* Basis: the Basis files that Basis_text holds, parsed once, in order.

   Entry point: [declarations].  Callers: whoever elaborates a program
   (Infer.program's [basis]). *)

(* Each file is parsed under its name, "basis/NAME", so a span in Basis
   code, and every fault, stop or refusal reported there, names the Basis
   file rather than reading as a place in the program. *)
let parse (path, text) =
  match Parse.program ~path text with
  | Ok declarations -> declarations
  | Error error ->
      Internal_error.unlocated
        ("a Basis file does not parse: " ^ Parse.describe error)

let parsed = lazy (List.concat_map parse Basis_text.files)

let declarations () = Lazy.force parsed
