(** Schema_entries: the message descriptors of a program, as Descriptors
    numbers them, in the vocabulary of the schema section its writer takes
    (Schema_section).  A table names a shape and a singleton by what they are;
    the image numbers the shapes (Layout.shapes) and places the singletons
    (Constant_section), so both must hold what the tables name, whether or not
    the program ever builds such an object: [vectors] and [with_singletons]
    say what. *)

(** The vector types whose objects a decode of the descriptors makes, each
    with the place of the first message type of its descriptor.  The shapes of
    the constructors follow from the program's datatypes. *)
val vectors : Descriptors.t -> (Core_type.leaf * Span.t) list

(** [with_singletons descriptors objects] is [objects], the program's constant
    objects in the order of their numbers, and after them an object for each
    image singleton that a table names and [objects] lacks. *)
val with_singletons :
  Descriptors.t -> Core_ir.constant_object list -> Core_ir.constant_object list

(** [entries shapes constants descriptors] is each descriptor in the order of
    its number.  A shape or a singleton the image lacks stops as an internal
    error. *)
val entries :
  Layout.shapes ->
  Constant_section.t ->
  Descriptors.t ->
  Schema_section.descriptor list
