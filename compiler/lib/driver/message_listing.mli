(** Message_listing: the part of a build's listing that shows the app's message
    limit and the program's message descriptors: for each, by its number in the image, the types it
    serves, its figures and its codec table, with the constructors' names and
    the shape IDs. *)

(** [text ~message_limit shapes descriptors] is that part, the limit alone for
    a program without a descriptor. *)
val text : message_limit:int -> Layout.shapes -> Descriptors.t -> string
