(** Basis_text: the Basis files, generated from basis/ by Embed (see
    dune). *)

(** Each file's path in the tree, as "basis/list.sml", and its text, in
    the order the closed program elaborates them. *)
val files : (string * string) list
