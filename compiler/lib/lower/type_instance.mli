(** Type_instance: what a use of a polymorphic binder makes of the variables
    its type quantifies, read off the binder's type and the use's.

    A type is read in one of two ways.  [bindings] opens every seal, as leaves
    are found, so a variable that only an argument of a sealed type names, and
    no value of the type shows, is not met.  The others keep the seals, as the
    types of messages do, so such a variable is met like any other. *)

(** [bindings span group ~generic ~at]: each variable of [group] that
    [generic] has, in the order it is first met, with the type that [at], an
    instance of [generic] at the use [span], has in its place.  It walks the
    types as they are written out, so the caller bounds [at] first. *)
val bindings :
  Span.t ->
  Types.variable list ->
  generic:Types.t ->
  at:Types.t ->
  (Types.variable * Types.t) list

(** [sealed_bindings ~limit] is [bindings] keeping the seals.  Of two seals that
    differ, the one declared later is opened, until both types are sealed
    alike or not at all.  [None] where the walk meets more than [limit] nodes,
    at which it stops, so no caller bounds the types first. *)
val sealed_bindings :
  limit:int ->
  Span.t ->
  Types.variable list ->
  generic:Types.t ->
  at:Types.t ->
  (Types.variable * Types.t) list option

(** The variables of [ty], the arguments of sealed types included, each as
    often as it is written, or [None] past [limit] nodes. *)
val variables : limit:int -> Types.t -> Types.variable list option
