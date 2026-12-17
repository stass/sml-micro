(* expect-error: Type Source_text.character is not a subtype of char *)
(* The byte of a character literal may be a control character or not
   UTF-8 at all; it reaches output only through
   Source_text.escaped_character.  The coercion also fails while the type
   is abstract, not merely private. *)

let raw : Ast.literal -> string = function
  | Ast.Char byte -> String.make 1 (byte :> char)
  | _ -> ""
