(** Dominators of a graph whose nodes are numbered from 0, the root, by the
    iteration of Cooper, Harvey and Kennedy: passes over the nodes in
    reverse postorder until no immediate dominator changes.  The one
    computation of dominators in the compiler, which the SSA checker uses
    for blocks (Ssa_check) and the derivation of one continuation for
    functions (One_continuation). *)

type t = {
  order : int list;
      (** the nodes the root reaches, in reverse postorder, the root
          first *)
  idom : int array;
      (** each node's immediate dominator: the root its own, and [-1] for
          a node the root does not reach *)
}

(** [of_successors successors] are the dominators of the graph in which
    node [n] has an edge to each node of [successors.(n)].  Every
    successor must be a node of the graph. *)
val of_successors : int list array -> t
