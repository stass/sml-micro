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
  | Nullable
      (** an [option] of a type that is one non-nullable reference: one
          nullable reference, null for [NONE] *)
  | Flat of { tagged : bool; payload : word list }
      (** a tag word holding the constructor's number when [tagged] (two
          or more constructors), then the payload words of the widest
          constructor, at most three, every reference among them nullable
          when [tagged]; without a tag, exactly the one constructor's
          payload words, none for a nullary one *)
  | Boxed
      (** one non-nullable reference to an object: recursive, a payload
          wider than three words, or a position that is a scalar under one
          constructor and a reference under another *)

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

(** [words t leaf] is the words of a value of [leaf], in order: one
    scalar for [bool], [char] and an integer type up to 32 bits, two for a
    64-bit integer (low word first), and a datatype's by its
    representation, a flat one's tag first. *)
val words : t -> Core_type.leaf -> word list

(** [count t leaves] is the number of words of a sequence of leaves. *)
val count : t -> Core_type.leaf list -> int
