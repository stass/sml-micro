(** Infer: type inference for SMLMicro programs: Hindley-Milner with the value
    restriction and monomorphic recursion inside a recursive group, over
    the core forms of the syntax tree and structures without signatures,
    giving the typed tree. *)

(** A closed program: its typed tree, and the environment it leaves, in
    which an app's entry is looked up (Mono.program).  Private: only [program]
    makes one, so the tree and the environment are of one elaboration. *)
type closed = private {
  typed : Typed_tree.program;
  basis : Typed_tree.program;
      (** the Basis's items, with which [typed] starts *)
  environment : Env.t;
  basis_environment : Env.t;
      (** the environment the Basis leaves, in which the program is
          elaborated: the Basis's own structures, whatever names the
          program later declares *)
  binders : Value_var.supply;
      (** the supply [typed]'s binders came from, so a binder a later
          stage makes for the tree differs from every binder in it *)
}

(** [program ~basis ast] is the closed program the Basis's declarations
    [basis] and the program's [ast] make, or the first type error in their
    order.  The Basis is elaborated first, in the environment the compiler
    declares (Initial), and the program in the environment the Basis
    leaves; the typed tree holds the Basis's declarations, then the
    program's.  [basis] is Basis.declarations for every program a user
    writes. *)
val program : basis:Ast.program -> Ast.program -> (closed, Type_error.t) result
