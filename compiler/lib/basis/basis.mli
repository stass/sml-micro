(** Basis: the declarations of the Basis, the SMLMicro source of basis/
    that the build carries inside the compiler (design 8, "Order"). *)

(** [declarations ()] is the declarations of every Basis file, in the
    order the closed program elaborates them, which Infer.program takes as
    the program's first items.  The files are parsed once, at the first
    call.  A file that does not parse is a defect of the compiler's own
    source: an internal error that names the file (Internal_error). *)
val declarations : unit -> Ast.program
