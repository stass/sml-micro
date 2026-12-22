(** Basis_fixture: a test program elaborated as every program is, after
    the Basis (Basis.declarations), and the parts of the answers that are
    the program's own: the Basis's declarations and bindings come first,
    as many as the Basis alone gives. *)

(** [closed program] is Infer.program with the Basis. *)
val closed : Ast.program -> (Infer.closed, Type_error.t) result

(** [infer program] is the typed tree of [closed program]. *)
val infer : Ast.program -> (Typed_tree.program, Type_error.t) result

(** [program_part typed] is [typed] without the Basis's declarations. *)
val program_part : Typed_tree.program -> Typed_tree.program

(** [basis_binder closed ~structure name] is the binder of [name] in the
    Basis's own structure [structure], if any. *)
val basis_binder : Infer.closed -> structure:string -> string -> Value_var.t option

(** [program_bindings bindings] is [bindings], answered by Eval.program
    for a program with the Basis, without the Basis's. *)
val program_bindings : Eval.binding list -> Eval.binding list
