(** Layout: the words of every leaf type of a program (design 6, "Slots"
    and "Representation of datatypes"; normative form [spec/layout]).
    Computed once, right after monomorphization, from the program's
    datatype instances in the order Mono declares them (design 8,
    "Monomorphization"): lowering counts the 12-word limits of a call in
    these words and slot assignment takes them as they are.  The core IR
    itself names no slot.

    It also gives the payload words of the object each constructor of a
    boxed datatype builds, from which its reference bitmap follows, and
    refuses a datatype whose object would exceed the limit of a shape with
    a reference bitmap.  [Layout_facts] writes all of it as
    [spec/layout]'s facts. *)

(** One 32-bit word of a value: a scalar, a reference that is never null,
    or a reference that may be null ([spec/layout]'s letters [s], [r] and
    [n]). *)
type word = Scalar | Reference | Nullable_reference

(** How a datatype instance is represented (design 6, steps 1 to 6). *)
type representation =
  | Enumeration
      (** two or more constructors, all nullary: one scalar word holding
          the constructor's number *)
  | Nullable of { null : int }
      (** two constructors, one nullary and one whose payload is one
          non-nullable reference, in either order: that reference,
          nullable, null for the nullary constructor, numbered [null] *)
  | Flat of { tagged : bool; payload : word list }
      (** a tag word holding the constructor's number when [tagged] (two
          or more constructors), then the payload words of the widest
          constructor, at most three, every reference among them nullable
          when [tagged]; without a tag, exactly the one constructor's
          payload words, none for a nullary one *)
  | Boxed of { null : int option; constructor_count : int }
      (** one reference to an object for each value of a constructor with
          a payload: reaching itself and not exempt (step 1), a payload
          wider than three words, or a position that is a scalar under one
          constructor and a reference under another.  [null] numbers its
          first nullary constructor, if it has one, which is null, so the
          reference is nullable exactly when [null] is given; every
          further nullary constructor is an image singleton.
          [constructor_count] is how many it has. *)

(** The layouts of one program's datatype instances. *)
type t

(** The payload words a shape with a reference bitmap holds at most
    (design 6, "Limits"; [spec/layout]'s bound [object_payload_words]). *)
val max_object_payload_words : int

(** A constructor of a boxed datatype whose object would need [words]
    payload words, more than [max_object_payload_words]. *)
type too_large = {
  datatype : Core_type.datatype;
  constructor : string;
  words : int;
}

(** [program declarations] lays out every instance of [declarations], a
    program's datatype instances in any order, in time linear in the
    instances and their payloads, or gives the first boxed constructor, in
    the order of [declarations], whose object exceeds the limit (design 6:
    "A type whose boxed representation would exceed 256 payload words is
    rejected at compile time").  A payload naming an instance with no
    declaration stops as an internal error. *)
val program : Core_ir.datatype_declaration list -> (t, too_large) result

(** The declarations [program] was given, in the order given. *)
val declarations : t -> Core_ir.datatype_declaration list

(** [representation t datatype]: an instance not among the program's
    declarations stops as an internal error. *)
val representation : t -> Core_type.datatype -> representation

(** [null_constructor t datatype] is the number of the datatype's null
    constructor (design 6, the paragraph after step 7): the nullary
    constructor of a [Nullable] one, the first nullary constructor of a
    [Boxed] one, and none for any other.  A datatype of one constructor
    has none of its own, even when its payload is a nullable reference. *)
val null_constructor : t -> Core_type.datatype -> int option

(** [words t leaf] is the words of a value of [leaf], in order: one
    scalar for [bool], [char] and an integer type up to 32 bits, two for a
    64-bit integer (low word first), and a datatype's by its
    representation, a flat one's tag first. *)
val words : t -> Core_type.leaf -> word list

(** [expansion t datatype number] is the words of the payload of
    constructor [number] (from zero, in declaration order) of [datatype],
    in order: step 2's expansion, whatever the datatype's representation.
    A payload without words is nullary. *)
val expansion : t -> Core_type.datatype -> int -> word list

(** [object_words t datatype number] is the payload words, word 0 first,
    of the object constructor [number] of a [Boxed] [datatype] builds: its
    expansion, since the tag is in the shape and not in the payload.  None
    for a constructor without payload words, which is the null constructor
    or an image singleton.  A datatype that is not [Boxed] stops as an
    internal error. *)
val object_words : t -> Core_type.datatype -> int -> word list option

(** [count t leaves] is the number of words of a sequence of leaves. *)
val count : t -> Core_type.leaf list -> int
