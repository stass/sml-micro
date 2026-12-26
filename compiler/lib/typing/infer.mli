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
      (** the Basis's items, before which [typed] has the structures of the
          Basis's own kinds alone *)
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

(** The name of the structure of an app's services, which no kind of device may
    have for its own. *)
val services_structure : string

(** A process class whose one process the program names by its service. *)
type service = { class_name : string; entry : Ast.long_name }

(** [app ~basis ~kinds ~services ast] is [program ~basis ast] where the program
    has the structure of each of [kinds] (Kind_structure) beside those of the
    Basis, whose names are others.  The structure of a kind that is the Basis's
    own is made for [basis] alone, which sees it under its name and may declare
    its own of that name: the program has what the Basis binds and no more.  The
    program can read [Services.NAME], for each of [services], of type
    ['a service].  The ['a] is one type, that of the messages of the mailbox which the class's
    entry takes, unit where the entry leaves it free.  What names it first
    settles it: the entry's declaration, or a use before that one, whose own
    declaration must then fix it.  An entry
    whose mailbox has messages of another type is refused at its name, and so is
    one that takes no mailbox where the program names the service; an entry
    that the program lacks is left to Process_entry.  A top-level structure
    [Services] of the program is refused, also where [services] is empty. *)
val app :
  basis:Ast.program ->
  kinds:Device_kind.structure list ->
  services:service list ->
  Ast.program ->
  (closed, Type_error.t) result
