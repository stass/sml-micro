(** Constant_section: the constant objects of a program placed in the
    image's constant section and written there.  Each object is one header
    word, which states its payload words and the shape of its type, then
    its payload: the count word where its element description has one,
    then its elements, packed bytes or the run of each element's words.
    Objects follow one another from offset 0 in the order of their
    numbers, so an object whose elements reference others follows them,
    and a reference to an object is the image reference to its header. *)

type t

(** Why a program's constants are not written, at [span], the use that
    reached the object: the section cannot hold them ([Too_large]: an
    object past the payload words a header states, or a section past the
    bytes image references reach), or an element holds a constant no
    instruction or object of the section yet represents ([Not_compiled]). *)
type refusal =
  | Too_large of { span : Span.t; bytes : int }
  | Not_compiled of { span : Span.t; what : Select.not_compiled }

val describe : refusal -> string

(** [place layout shapes objects] gives each of [objects], in the order
    of their numbers from 0, its offset in the section. *)
val place :
  Layout.t -> Layout.shapes -> Core_ir.constant_object list -> (t, refusal) result

(** The placement of a program with no constant objects. *)
val empty : t

(** [reference t id] is the image reference word to the object numbered
    [id]. *)
val reference : t -> int -> int

(** [bytes t ~words] is the section: each object's header and payload,
    with [words] giving the words a run element's leaf constant occupies,
    as in slots. *)
val bytes : t -> words:(Core_ir.constant -> int list) -> string
