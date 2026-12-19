(** The shape section of an image (design section 10, "Container version
    1"; design 6, "Object layout", "Vectors"), as the bytes the runtime's
    admission takes (runtime/src/admission.h, [smlm_sections_t]): the one
    writer of it.  The head, the two words of an entry, their fields, the
    kinds' IDs and every bound are facts of spec/image (part 4), read
    through the generated Image module.  The container around it is
    Container's. *)

(** The payload of a shape read through a reference bitmap: its [slots]
    and the bitmap words of [Layout.bitmap], one for each 32 slots or part
    of them. *)
type payload = { slots : int; bitmap : int list }

(** The width of a packed array's element: one byte or two. *)
type packed_width = One_byte | Two_bytes

(** One shape of the table, in the vocabulary of the image: each kind
    carries the fields spec/image's [kind_uses] gives it and no other, so
    every field a kind does not use is zero by construction.  [tag] is a
    constructor's number, [array] the shape ID of the array type a vector
    freezes, and [function_id] the function a closure's call enters, its
    payload the closure's captured words. *)
type entry =
  | Constructor of { tag : int; payload : payload }
  | Cell of payload
  | Packed_array of packed_width
  | Run_array of payload
  | Vector of { array : int }
  | Closure of { function_id : int; payload : payload }

(** The section's bytes, made only by [write]. *)
type t = private string

(** [write entries] is the shape section of [entries], the entry at index
    x of the list describing the shape ID x plus [Image.builtin_shapes]: no
    bytes when there are none (a section of no bytes holds no shape), else
    the head with their count, an entry for each, and then the bitmap
    words.  Shapes with equal bitmaps share their words, each placed where
    its first shape is written, so the bytes depend on [entries] alone.

    [Error Shape_section_size] when there are more entries than a table
    holds ([Image.max_table_shapes]).

    What admission requires beyond these is its caller's: slots within
    their bounds, a vector naming an array shape (Layout).

    @raise Invalid_argument when a value does not fit its field or a
    payload's bitmap is not one word for each 32 slots: Layout never makes
    such a shape. *)
val write : entry list -> (t, Image.shape_rule) result
