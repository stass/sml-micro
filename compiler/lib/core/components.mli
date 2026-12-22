(** Components: the strongly connected components of a graph, by Tarjan's
    algorithm: one depth-first walk. *)

(** [of_successors successors]: the components of the graph whose nodes
    are the indices of [successors], each with an edge to every node of
    its element.  A component comes after every other component one of its
    nodes has an edge to; where the graph leaves the order open, the walk
    does, which starts at the nodes in order and follows edges in the
    order given, so the same graph gives the same list. *)
val of_successors : int list array -> int list list
