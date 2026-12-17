(** Parse: SMLMicro source text as a syntax tree (design 8, step 1). *)

type problem = Parse_types.problem

type error = Parse_types.error

(** The largest source text read, in bytes.  The parser's memory is linear
    in the text, so this bounds it. *)
val max_source_bytes : int

(** The deepest nesting of nodes a tree may have (Nesting), which bounds
    every recursive walk of the tree. *)
val max_nesting : int

(** [program ~path text] is the declarations [text] spells, or the first
    error in it; every span of either names the file [path], as given
    (Source_text.path).  [text] and [path] are untrusted: any strings get
    an answer.  Nothing here bounds [path], which each diagnostic copies
    escaped: the reader that supplies it does (Driver.max_path_bytes). *)
val program : path:string -> string -> (Ast.program, error) result

(** [describe error] is one line of text that says where and what, without
    a newline.  It quotes nothing from the source, and names the file only
    escaped (Span.describe). *)
val describe : error -> string
