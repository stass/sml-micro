(** Layout_facts: a program's layouts as [spec/layout]'s facts (design 6,
    "Representation of datatypes": the specification is the normative
    form of the algorithm [Layout] implements).  A test gives
    [declarations] to the specification and requires the rows it derives
    to be exactly [results], so the compiler's layouts are compared with
    the specification's and never copied from it.

    Datatype instances are named [d0], [d1], ... in the order
    [Layout.declarations] gives them, and constructor [k] of [d<i>] is
    [d<i>_<k>]; a leaf type is named by its built-in name ([u32], [real],
    [f32]), [bool] and [char] being declared as further scalars.  A
    tuple or record is already its leaves in the core IR, so no product
    is stated: the leaves of a payload are its components in order. *)

(** The input relations: [scalar] for [bool] and [char], and each
    instance as a [datatype] block holding its [exempt] mark, its
    [constructor]s and their [arg]s. *)
val declarations : Layout.t -> string

(** The result relations the compiler decides, for every instance:
    [repr], [layout] where it is not boxed, [expansion] of each
    constructor, [tag], [null_constructor], [singleton], [box] and
    [bitmap] for the objects of a boxed one, and [scalar_only] where its
    words hold no reference. *)
val results : Layout.t -> string
