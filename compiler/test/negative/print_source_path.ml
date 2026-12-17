(* expect-error: Type Source_text.path is not a subtype of string *)
(* The name of a source file comes from the command line or a manifest and
   may hold control characters and bidi overrides; it reaches output only
   through Source_text.escaped_path, as Span.describe writes it.  The
   coercion also fails while the type is abstract, not merely private. *)

let raw (span : Span.t) = (span.file :> string)
