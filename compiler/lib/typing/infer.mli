(** Infer: type inference for SMLMicro programs (design 4, "Static and
    dynamic rules"; design 8, step 2): Hindley-Milner with the value
    restriction and monomorphic recursion inside a recursive group, over
    the core forms of the syntax tree and structures without signatures,
    giving the typed tree. *)

(** [program ~basis ast] is the typed tree of the closed program the
    Basis's declarations [basis] and the program's [ast] make, or the first
    type error in their order.  The Basis is elaborated first, in the
    environment the compiler declares (Initial), and the program in the
    environment the Basis leaves; the typed tree holds the Basis's
    declarations, then the program's.  [basis] is Basis.declarations for
    every program a user writes. *)
val program :
  basis:Ast.program -> Ast.program -> (Typed_tree.program, Type_error.t) result
