(** Message_listing: the part of a build's listing that shows the program's
    message descriptors: for each, by its number in the image, the types it
    serves, its figures and its codec table, with the constructors' names and
    the shape IDs. *)

(** [text shapes descriptors] is that part, nothing for a program without a
    descriptor. *)
val text : Layout.shapes -> Descriptors.t -> string
