(** The schema section of an image, the codec tables of its message
    descriptors with their figures: the one writer of it.  The head, the
    record of a descriptor, the words of a table, their fields and every id
    are facts of spec/image (part 10), read through the generated Image
    module; what a table means is [spec/codec]'s.  The container around it is
    Container's. *)

(** A run: its entries in order. *)
type run = entry list

(** An entry, in the vocabulary of the image.  [shape] is a shape ID, and
    [word] the word offset of a singleton's header in the constant
    section. *)
and entry =
  | Leaf of Image.table_leaf
  | Vector of { shape : int; element : run }
  | Datatype of datatype

(** The alternatives are those of the constructors in order, each of its
    representation, so none is written where no reader takes it. *)
and datatype =
  | Flat of { slots : int; layout : int list; alternatives : in_place list }
      (** [layout] is the reference bitmap of the [slots], the tag the first *)
  | Nullable of alternative_or_null list
  | Boxed of boxed list

(** [unused] slots are filled with zero after the tag and the run. *)
and in_place = Empty of { unused : int } | Run of { run : run; unused : int }

(** Null, or the run whose one slot is the reference. *)
and alternative_or_null = Null | Payload of run

and boxed =
  | Null_reference
  | Singleton of { word : int }
  | Object of { shape : int; run : run }

type descriptor = {
  slots : int;
  objects : int;
  words : int;
  smallest : int;
  largest : int;
  table : run;
}

(** The section's bytes, made only by [write]. *)
type t = private string

(** The section of an image without a descriptor: no bytes. *)
val empty : t

(** [write descriptors] is the schema section of [descriptors], the one at
    index n of the list the descriptor numbered n.  The bytes depend on
    [descriptors] alone.

    What a table must satisfy beyond its layout is its caller's.

    @raise Invalid_argument when there are more descriptors than numbers for
    them, a constructor's run is empty, or a value does not fit its field: the sendable check bounds every
    table and every figure far below. *)
val write : descriptor list -> t
