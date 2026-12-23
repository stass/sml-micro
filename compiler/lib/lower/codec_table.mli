(** Codec_table: the codec table of a message type, the entries that every
    walk over a message follows: the walk that sizes a value, the one that
    encodes it and the one that decodes it.  Its normative form is
    [spec/codec]; the sendable check (Sendable) makes it.

    A run is entries in a row, whose slots are in a row too.  A type without
    a byte on the wire has no entry, nor has a datatype whose value is the
    payload of its one constructor.  Every other use of a datatype is an entry
    of its own, so a datatype used twice has two entries that name one
    shape.  A table names a shape by what it describes (Layout.subject); the
    image's shape section numbers it. *)

type representation =
  | Flat  (** a tag word, then the payload in place *)
  | Nullable  (** the reference that is the payload, or null *)
  | Boxed of Core_type.datatype
      (** one reference; the object of an alternative, a singleton too, is
          of the shape of this datatype's constructor of that number *)

type entry =
  | Fixed of Codec.leaf  (** a number: a leaf without a count *)
  | Byte_string of Codec.leaf  (** [Bytes] or [String] *)
  | Vector of vector
  | Datatype of datatype

(** The object is of the shape of the vector of [elements], described by
    [description]; [element_run] is the run of one element, empty for an
    element without a byte. *)
and vector = {
  elements : Core_type.leaf list;
  description : Layout.element;
  element_run : entry list;
}

(** [layout] is the words the datatype takes where it stands, and the
    alternatives are those of its constructors in order, each written on the
    wire as its number in [tag_bytes] bytes. *)
and datatype = {
  representation : representation;
  layout : Layout.word list;
  alternatives : alternative list;
}

(** [constructor] is a name for diagnostics and listings, and no part of a
    table's content. *)
and alternative = { constructor : string; action : action }

(** What a decode writes for a constructor. *)
and action =
  | Null
  | Singleton  (** the reference of the constructor's image singleton *)
  | In_place of { run : entry list; unused : int }
      (** the tag of a flat datatype, the run, empty for a constructor whose
          payload has no slot, and zero in [unused] more slots *)
  | Box of { payload : Layout.word list; run : entry list }
      (** the reference of a new object, whose [payload] words the run
          fills *)

(** The root run. *)
type t = entry list

(** [tag_bytes count] is the bytes of the number of one of [count]
    constructors, one or more: none for a single one. *)
val tag_bytes : int -> int

(** [text ~name table] writes the content of [table] out, each datatype
    called what [name] gives.  Where [name] tells every two datatypes of the
    program apart, two of its tables have one text exactly when they are the
    same table. *)
val text : name:(Core_type.datatype -> string) -> t -> string
