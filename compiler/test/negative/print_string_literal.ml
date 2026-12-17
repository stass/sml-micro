(* expect-error: Type Source_text.t is not a subtype of string *)
(* The text of a string literal is source text, which may hold control
   characters and bidi overrides; it reaches output only through
   Source_text.escaped.  The coercion also fails while the type is
   abstract, not merely private. *)

let raw : Ast.literal -> string = function
  | Ast.String text -> (text :> string)
  | _ -> ""
