(** Where a project file states what an image holds of it, for a program that
    words what became of the image and has no reader of project files.

    The text has a line for each need of the image, in the image's order, and
    then a line for each of its process classes, in the image's order too, each
    followed by the class's memory keys, that of a mailbox where it has one:

    {v
need LINE KIND FIELD NAME
class LINE SLOTS NAME
size LINE BYTES KEY
    v}

    LINE is a line of the project file, or 0 for what the file does not state.
    KIND is the name of the need's kind, FIELD the field of the record of devices,
    and the NAME of a need what the file asks for.  No word holds a space: the
    names are of Standard ML, but for the device's, which has none either. *)

(** [text manifest ~name_of classes] is that text; [classes] are those of the
    image, in the order of [manifest], and [name_of need] is the name of the
    need's kind. *)
val text :
  Manifest.t -> name_of:(Container.need -> string) -> Container.process_class list -> string
