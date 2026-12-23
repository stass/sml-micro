(** Constant_section: the constant objects of a program placed in the
    image's constant section and written there.  Each object is one header
    word, which states its payload words and the shape of its type, then
    its payload.  A vector's payload is the count word where its element
    description has one, then its elements, packed bytes or the run of
    each element's words; a constructor's is the words of its payload
    leaves, as many as its shape's bitmap states.  Objects follow one
    another from offset 0 in the order of their numbers, so an object
    whose contents reference others follows them, and a reference to an
    object is the image reference to its header. *)

type t

(** Why a program's constants are not written, at [span], the use that
    reached the object: the section cannot hold them, an object past the
    payload words a header states, or a section past the bytes image
    references reach. *)
type refusal = Too_large of { span : Span.t; bytes : int }

val describe : refusal -> string

(** [place shapes objects] gives each of [objects], in the order
    of their numbers from 0, its offset in the section. *)
val place : Layout.shapes -> Core_ir.constant_object list -> (t, refusal) result

(** [reference t id] is the image reference word to the object numbered
    [id]. *)
val reference : t -> int -> int

(** [construction t id] is the constructor and payload constants of the
    object numbered [id], which holds a constructor: what a switch on a
    reference to it decides by and its case reads.  An image singleton's
    payload has no word, so it has no constants to read: none. *)
val construction : t -> int -> Core_ir.constructor * Core_ir.constant list

(** Whether two constructors are one: the same number of one datatype. *)
val same_constructor : Core_ir.constructor -> Core_ir.constructor -> bool

(** [singleton t constructor] is the byte offset in the section of the image
    singleton of [constructor]; one the image lacks stops as an internal
    error. *)
val singleton : t -> Core_ir.constructor -> int

(** [bytes t ~words] is the section: each object's header and payload,
    with [words] giving the words a run element's leaf constant occupies,
    as in slots. *)
val bytes : t -> words:(Core_ir.constant -> int list) -> string
