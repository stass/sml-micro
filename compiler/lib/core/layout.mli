(** Layout: the words of every leaf type of a program (design 6, "Slots"
    and "Representation of datatypes"; normative form [spec/layout]).
    Computed once, right after monomorphization, from the program's
    datatype instances in the order Mono declares them (design 8,
    "Monomorphization"): lowering counts the 12-word limits of a call in
    these words and slot assignment takes them as they are.  The core IR
    itself names no slot.

    Only the words a value occupies in a frame, or as a component of a
    flat payload, are computed here.  The objects of boxed datatypes
    (payload words, shapes, reference bitmaps) join with the code that
    builds them. *)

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

(** [program declarations] lays out every instance of [declarations], a
    program's datatype instances in any order, in time linear in the
    instances and their payloads.  A payload naming an instance with no
    declaration stops as an internal error. *)
val program : Core_ir.datatype_declaration list -> t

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

(** [count t leaves] is the number of words of a sequence of leaves. *)
val count : t -> Core_type.leaf list -> int
