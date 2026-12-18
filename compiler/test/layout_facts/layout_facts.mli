(** Layout_facts: a program's layouts and shapes as [spec/layout]'s facts
    (design 6, "Representation of datatypes", "Object layout", "Vectors":
    the specification is the normative form of what [Layout] answers).  A
    test gives [declarations] to the specification and requires the rows
    it derives to be exactly [results], so the compiler's answers are
    compared with the specification's and never copied from it.

    Datatype instances are named [d0], [d1], ... in the order
    [Layout.declarations] gives them, and constructor [k] of [d<i>] is
    [d<i>_<k>]; the object type of the i-th object shape is [o<i>]; a
    leaf type is named by its built-in name ([u32], [real], [f32],
    [char]), [bool] being declared as a further scalar.  A tuple or record
    is already its leaves in the core IR: the leaves of a payload are its
    components in order, and an element of two or more leaves is stated as
    a product [p<i>] of them, numbered in the order of the shapes, without
    labels; an element of none is [unit].  The compiler has no closures
    yet, so no [closure] is stated. *)

(** The input relations: [scalar] for [bool]; each instance as a
    [datatype] block holding its [exempt] mark, its [constructor]s and
    their [arg]s; a [product] for each element of two or more leaves; and
    an [object_type] for each ref, array and vector shape of [shapes],
    which are [Layout.shapes] of the layout. *)
val declarations : Layout.t -> Layout.shape list -> string

(** The result relations the compiler decides: for every instance,
    [repr], [layout] where it is not boxed, [scalar_only] where its words
    hold no reference, and for each constructor [expansion], [tag],
    [null_constructor] and [singleton]; for every shape, [shape] with its
    kind, then [box] and [bitmap] for a reference bitmap (a constructor of
    a boxed datatype, a ref), [packed] or [run] with [count_word] and
    [capacity] for an array, [freezes] for a vector, and [element_slots]
    for both. *)
val results : Layout.t -> Layout.shape list -> string
