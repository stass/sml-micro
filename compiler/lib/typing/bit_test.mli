(** Bit_test: a bit pattern as a judgment over the clauses of a match
    reads it: the lengths of subject it admits, and the tests it makes
    besides, with the relation that says when two clauses make the same
    test.

    Two of a pattern's checks are facts about the subject's length: the
    presence of a field whose end is static says that the length is at
    least that end, and no input left over after a last field whose end is
    static says that it is exactly that end.  A pattern thus admits one
    length or every length from a constant up.  A static check is no test:
    typing made it, and a pattern it accepted passes it.  Every other check
    is a test: the content of a literal or a pin; a size, start or end
    check that reads a binder; and presence, or no input left over after
    the last field, at an end that reads one.

    Two tests are the same when they are the same check of a field and the
    two patterns agree on the formats and sizes of every field up to and
    including it, a size that reads a binder agreeing when it reads the
    binder of the same field, and, for a content test, on the literal or
    the pinned variable.  The names of binders do not matter.  The same
    formats and sizes take the same bits of every subject, so the same
    test gives the same answer in every clause of a match. *)

(** The lengths a pattern admits, in bits, before the subject's type is
    read: a [bytes] subject has only whole bytes. *)
type lengths =
  | Exactly of int  (** this one length *)
  | At_least of int  (** every length from this one up *)

(** A bit pattern as read. *)
type t

val read : Bit_pattern.t -> t

val lengths : t -> lengths

(** [tested p]: [p] makes a test. *)
val tested : t -> bool

(** [within a ~among:b]: every test [a] makes, [b] makes too. *)
val within : t -> among:t -> bool

(** [static_fields p]: how many of the first fields of [p] have a static
    end.  The only tests of those fields are of their contents. *)
val static_fields : t -> int

(** [shared_fields a b]: how many fields, from the first, [a] and [b] agree
    on, in formats and sizes: those are the same bits of every subject, read
    as the same value. *)
val shared_fields : t -> t -> int

(** The content test of a literal or a pin. *)
type content

(** [content p j]: the content test of field [j], where it has one. *)
val content : t -> int -> content option

val is_literal : content -> bool

(** Of one field that two patterns share: [same_content a b], the two
    content tests are one; [excludes a b], no value passes both, as for two
    literals that differ. *)
val same_content : content -> content -> bool

val excludes : content -> content -> bool

(** The work of [within a ~among:b] is at most [size a + size b] steps
    (fields compared and tests looked up), and that of [read] is linear in
    the pattern. *)
val size : t -> int
